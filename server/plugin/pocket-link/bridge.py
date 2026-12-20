"""Pont iroh -> API locale : un flux QUIC = une requête HTTP/1.1 relayée octet pour octet.

Contrat de fil (ALPN ``hermes-api/1``) : aucun octet de préfixe, aucun en-tête ajouté ; le client
termine son côté d'écriture, la fin du flux marque la fin de la réponse. Un pair inconnu voit sa
connexion fermée (403, ``non appaire``) avant tout flux.

``hermes-mgmt/1`` : même relais, vers le port de gestion, avec exactement une ligne
``X-Hermes-Peer: <64 hexa>`` insérée juste après la ligne de requête. ``hermes-pair/1`` : ouvert à
tout pair, un seul échange JSON (voir ``pairing.py``).

Jamais de contenu de requête ni d'en-tête dans les journaux : ils portent la clé API.
"""
from __future__ import annotations

import asyncio
import json
import logging
import time

from .pairing import MAX_CONCURRENT as MAX_PAIRING_CONNECTIONS
from .pairing import MAX_REQUEST_BYTES, READ_TIMEOUT, PairingService
from .state import DEFAULT_MGMT_PORT, PocketState, short

logger = logging.getLogger("pocket_link.bridge")

ALPN = b"hermes-api/1"
ALPN_MGMT = b"hermes-mgmt/1"
ALPN_PAIR = b"hermes-pair/1"
ALPNS = [ALPN, ALPN_MGMT, ALPN_PAIR]
MAX_REQUEST_LINE = 8 * 1024        # octets, ligne de requête d'un flux de gestion
PAIR_LINGER = 5.0                  # secondes laissées au client pour lire la réponse d'appairage

MAX_STREAMS_PER_CONNECTION = 32
MAX_CONNECTIONS = 8
LOCAL_CONNECT_TIMEOUT = 5.0        # secondes, connexion à l'API locale
STREAM_IDLE_TIMEOUT = 15 * 60.0    # secondes sans octet dans aucun sens (un agent peut rester silencieux en SSE)
REVOKE_POLL_INTERVAL = 2.0         # secondes, revérification d'une connexion ouverte
CHUNK = 65536

CLOSE_UNKNOWN_PEER = (403, b"non appaire")
CLOSE_REVOKED = (403, b"revoque")
CLOSE_BAD_ALPN = (400, b"alpn inconnu")
CLOSE_BUSY = (429, b"trop de connexions")
STREAM_BUSY = 429
STREAM_IDLE = 408


def _iroh():
    import iroh
    return iroh


class _Activity:
    def __init__(self):
        self.last = time.monotonic()

    def touch(self):
        self.last = time.monotonic()


class Bridge:
    def __init__(self, state: PocketState, api_port: int, *,
                 max_streams: int = MAX_STREAMS_PER_CONNECTION,
                 max_connections: int = MAX_CONNECTIONS,
                 connect_timeout: float = LOCAL_CONNECT_TIMEOUT,
                 idle_timeout: float = STREAM_IDLE_TIMEOUT,
                 revoke_poll: float = REVOKE_POLL_INTERVAL,
                 mgmt_port: int = DEFAULT_MGMT_PORT,
                 mgmt_script: str = "",
                 pairing: PairingService | None = None,
                 pair_timeout: float = READ_TIMEOUT):
        self.state = state
        self.api_port = api_port
        self.mgmt_port = mgmt_port
        self.mgmt_script = mgmt_script
        self.pairing = pairing
        self.pair_timeout = pair_timeout
        self._pairing_active = 0
        self.max_streams = max_streams
        self.max_connections = max_connections
        self.connect_timeout = connect_timeout
        self.idle_timeout = idle_timeout
        self.revoke_poll = revoke_poll
        self.endpoint = None
        self.endpoint_id = ""
        self._accept_task: asyncio.Task | None = None
        self._tasks: set[asyncio.Task] = set()
        self._connections: set = set()
        self._closing = False

    # --- cycle de vie ---

    async def start(self) -> str:
        iroh = _iroh()
        self.endpoint = await iroh.Endpoint.bind(iroh.EndpointOptions(
            preset=iroh.preset_n0(), alpns=ALPNS, secret_key=self.state.secret_key()))
        self.endpoint_id = str(self.endpoint.id())
        self.state.write_endpoint_id(self.endpoint_id)
        self.state.write_bridge_info(self.api_port, self.mgmt_port, self.mgmt_script)
        self._closing = False
        self._accept_task = asyncio.create_task(self._accept_loop())
        logger.info("pont iroh démarré (%s, API locale :%d)", short(self.endpoint_id), self.api_port)
        return self.endpoint_id

    async def stop(self) -> None:
        self._closing = True
        tasks = [t for t in (self._accept_task, *self._tasks) if t]
        for t in tasks:
            t.cancel()
        await asyncio.gather(*tasks, return_exceptions=True)
        self._tasks.clear()
        if self.endpoint is not None:
            try:
                await self.endpoint.close()
            except Exception:
                logger.debug("fermeture de l'endpoint en erreur", exc_info=True)
            self.endpoint = None
        self.state.clear_bridge_info()
        logger.info("pont iroh arrêté")

    def _spawn(self, coro) -> asyncio.Task:
        task = asyncio.create_task(coro)
        self._tasks.add(task)
        task.add_done_callback(self._tasks.discard)
        return task

    # --- acceptation ---

    async def _accept_loop(self) -> None:
        while not self._closing:
            try:
                incoming = await self.endpoint.accept_next()
            except asyncio.CancelledError:
                raise
            except Exception as exc:
                if self._closing:
                    return
                logger.warning("acceptation en erreur : %s", type(exc).__name__)
                await asyncio.sleep(0.2)
                continue
            if incoming is None:
                return
            self._spawn(self._serve(incoming))

    async def _serve(self, incoming) -> None:
        conn = None
        try:
            conn = await (await incoming.accept()).connect()
            peer = str(conn.remote_id())
            alpn = conn.alpn()
            if alpn == ALPN_PAIR:
                await self._serve_pairing(conn, peer)
                return
            if alpn not in (ALPN, ALPN_MGMT):
                logger.info("ALPN refusé pour %s", short(peer))
                conn.close(*CLOSE_BAD_ALPN)
                return
            if peer not in self.state.peers():
                logger.info("pair inconnu refusé : %s", short(peer))
                conn.close(*CLOSE_UNKNOWN_PEER)
                return
            if len(self._connections) >= self.max_connections:
                logger.warning("trop de connexions, %s refusé", short(peer))
                conn.close(*CLOSE_BUSY)
                return
            self._connections.add(conn)
            try:
                await self._serve_connection(conn, peer, alpn == ALPN_MGMT)
            finally:
                self._connections.discard(conn)
        except asyncio.CancelledError:
            raise
        except Exception as exc:
            logger.warning("connexion en erreur : %s", type(exc).__name__)

    async def _serve_connection(self, conn, peer: str, mgmt: bool = False) -> None:
        logger.info("appareil connecté : %s", short(peer))
        streams: set[asyncio.Task] = set()
        watcher = asyncio.create_task(self._watch_revocation(conn, peer))
        try:
            while True:
                try:
                    bi = await conn.accept_bi()
                except asyncio.CancelledError:
                    raise
                except Exception:
                    return                      # connexion fermée (par le pair, la révocation ou l'arrêt)
                if peer not in self.state.peers():
                    self._revoke(conn, peer)
                    return
                if len(streams) >= self.max_streams:
                    logger.warning("trop de flux simultanés pour %s", short(peer))
                    await self._refuse_stream(bi)
                    continue
                task = asyncio.create_task(self._stream(bi, peer if mgmt else None))
                streams.add(task)
                task.add_done_callback(streams.discard)
        finally:
            watcher.cancel()
            for t in list(streams):
                t.cancel()
            await asyncio.gather(watcher, *streams, return_exceptions=True)
            logger.info("appareil déconnecté : %s", short(peer))

    async def _watch_revocation(self, conn, peer: str) -> None:
        """La révocation vient d'un autre processus (le CLI) : on relit la liste périodiquement."""
        while True:
            await asyncio.sleep(self.revoke_poll)
            if peer not in self.state.peers():
                self._revoke(conn, peer)
                return

    @staticmethod
    def _revoke(conn, peer: str) -> None:
        logger.info("appareil révoqué, connexion fermée : %s", short(peer))
        try:
            conn.close(*CLOSE_REVOKED)
        except Exception:
            pass

    @staticmethod
    async def _refuse_stream(bi) -> None:
        for call in (bi.recv().stop, bi.send().reset):
            try:
                await call(STREAM_BUSY)
            except Exception:
                pass

    # --- appairage ---

    async def _serve_pairing(self, conn, peer: str) -> None:
        if self.pairing is None or self._pairing_active >= MAX_PAIRING_CONNECTIONS:
            logger.warning("appairage refusé pour %s : indisponible ou trop de connexions", short(peer))
            conn.close(*CLOSE_BUSY)
            return
        self._pairing_active += 1
        try:
            await asyncio.wait_for(self._pair_exchange(conn, peer), self.pair_timeout * 2 + PAIR_LINGER + 15)
        except asyncio.TimeoutError:
            pass
        finally:
            self._pairing_active -= 1
            try:
                conn.close(0, b"")
            except Exception:
                pass

    async def _pair_exchange(self, conn, peer: str) -> None:
        try:
            bi = await asyncio.wait_for(conn.accept_bi(), self.pair_timeout)
        except Exception:
            return
        recv, send = bi.recv(), bi.send()

        async def read_request() -> bytes:
            data = b""
            while len(data) <= MAX_REQUEST_BYTES:
                chunk = await recv.read(MAX_REQUEST_BYTES + 1 - len(data))
                if not chunk:
                    break
                data += chunk
            return data

        try:
            raw = await asyncio.wait_for(read_request(), self.pair_timeout)
        except Exception:
            raw = b""                              # lecture interrompue ou trop lente : requête invalide
        try:
            reply = await self.pairing.handle(raw, peer)
        except Exception as exc:
            logger.warning("appairage en erreur : %s", type(exc).__name__)
            reply = {"ok": False, "error": "requete_invalide"}
        try:
            await send.write_all(json.dumps(reply).encode())
            await send.finish()
            await asyncio.wait_for(conn.closed(), PAIR_LINGER)     # laisse le client lire avant de fermer
        except Exception:
            pass

    # --- relais d'un flux ---

    async def _read_request_line(self, recv) -> bytes | None:
        """Lit jusqu'à la fin de la ligne de requête (CRLF) ; None si elle dépasse 8 Kio ou n'arrive pas."""
        buf = b""
        while b"\r\n" not in buf:
            if len(buf) > MAX_REQUEST_LINE:
                return None
            chunk = await asyncio.wait_for(recv.read(CHUNK), self.idle_timeout)
            if not chunk:
                return None
            buf += chunk
        if buf.index(b"\r\n") > MAX_REQUEST_LINE:
            return None
        return buf

    async def _stream(self, bi, mgmt_peer: str | None = None) -> None:
        recv, send = bi.recv(), bi.send()
        finished = False
        writer = None
        port = self.api_port if mgmt_peer is None else self.mgmt_port
        try:
            head = b""
            if mgmt_peer is not None:
                buf = await self._read_request_line(recv)
                if buf is None:
                    logger.warning("flux de gestion refusé : ligne de requête absente ou trop longue")
                    await self._refuse_stream(bi)
                    return
                end = buf.index(b"\r\n") + 2
                head = buf[:end] + b"X-Hermes-Peer: " + mgmt_peer.encode() + b"\r\n" + buf[end:]
            try:
                reader, writer = await asyncio.wait_for(
                    asyncio.open_connection("127.0.0.1", port), self.connect_timeout)
                if head:
                    writer.write(head)
                    await writer.drain()
            except (OSError, asyncio.TimeoutError):
                logger.warning("port local injoignable (%d) : flux fermé", port)
                await send.finish()
                finished = True
                await recv.stop(0)
                return
            activity = _Activity()
            up = asyncio.create_task(self._pump_up(reader, send, activity))
            down = asyncio.create_task(self._pump_down(recv, writer, activity))
            watchdog = asyncio.create_task(self._watch_idle(activity, up, down))
            try:
                results = await asyncio.gather(up, down, return_exceptions=True)
            finally:
                watchdog.cancel()
            finished = results[0] is None       # _pump_up a terminé par finish()
        except asyncio.CancelledError:
            raise
        except Exception as exc:
            logger.warning("flux en erreur : %s", type(exc).__name__)
        finally:
            if writer is not None:
                writer.close()
            if not finished:
                try:
                    await send.reset(STREAM_IDLE)
                except Exception:
                    pass

    async def _watch_idle(self, activity: _Activity, *pumps: asyncio.Task) -> None:
        interval = max(0.05, min(self.idle_timeout / 4, 30.0))
        while True:
            await asyncio.sleep(interval)
            if time.monotonic() - activity.last >= self.idle_timeout:
                logger.info("flux inactif depuis plus de %.0f s : fermé", self.idle_timeout)
                for p in pumps:
                    p.cancel()
                return

    @staticmethod
    async def _pump_up(reader, send, activity: _Activity) -> None:
        """API locale -> appareil."""
        while True:
            chunk = await reader.read(CHUNK)
            if not chunk:
                break
            await send.write_all(chunk)
            activity.touch()
        await send.finish()

    @staticmethod
    async def _pump_down(recv, writer, activity: _Activity) -> None:
        """Appareil -> API locale."""
        try:
            while True:
                chunk = await recv.read(CHUNK)
                if not chunk:
                    break
                writer.write(chunk)
                await writer.drain()
                activity.touch()
        finally:
            try:
                writer.write_eof()
            except Exception:
                pass
