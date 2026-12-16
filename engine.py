"""Local clean-room DJ Copilot engine for Serato DJ Pro 4.

Reads strictly READ-ONLY from the user's own Serato 4 SQLite library (`master.sqlite`),
subcrates (`~/Music/_Serato_/Subcrates/*.crate`), and audio folder (`~/all DJ folders/`).
Reuses Camelot mapping and tag readers from `~/Автоматизация/serato-cues/`.
"""

from __future__ import annotations

import json
import math
import os
import re
import sqlite3
import sys
import threading
import time
from collections import Counter, defaultdict
from dataclasses import dataclass
from pathlib import Path
from typing import Any

import numpy as np

SERATO_PREP_ROOT = (Path.home() / "Автоматизация/serato-cues")
if str(SERATO_PREP_ROOT) not in sys.path:
    sys.path.insert(0, str(SERATO_PREP_ROOT))

from serato_prep.analyzer import FAST_SR, decode_audio  # noqa: E402
from serato_prep.setbuilder import Camelot, fmt_camelot, harmonic_cost, to_camelot  # noqa: E402
from serato_prep.tags import SUBCRATES_DIR, list_crates, read_crate_tracks, read_track_metadata  # noqa: E402

COPILOT_DIR = (Path.home() / "Автоматизация/dj-copilot")
CACHE_DB = COPILOT_DIR / "copilot_cache.sqlite"
SERATO_MASTER_DB = Path.home() / "Library/Application Support/Serato/Library/master.sqlite"
SERATO_MASTER_WAL = Path.home() / "Library/Application Support/Serato/Library/master.sqlite-wal"
WATCH_ROOT = Path.home() / "all DJ folders"
REPORTS_DIR = SERATO_PREP_ROOT / "reports"

AUDIO_EXTS = {".mp3", ".m4a", ".wav", ".flac", ".aiff", ".aif"}
TAGGED_EXTS = {".mp3", ".m4a"}
VECTOR_DIM = 12


def _resolve_portable_path(portable_id: str) -> Path | None:
    if not portable_id:
        return None
    rel = portable_id.lstrip("/")
    p_root = Path("/") / rel
    if p_root.is_file():
        return p_root
    p_t7 = Path("/Volumes/T7") / rel
    if p_t7.is_file():
        return p_t7
    return None


def _norm_path(path: Path) -> str:
    return os.path.normpath(str(path))


def _clean_tag(text: str) -> str:
    s = (text or "").strip()
    if ", " in s:
        half = len(s) // 2
        if len(s) % 2 == 0 and s[half - 1:half + 1] == ", " and s[:half - 1] == s[half + 1:]:
            return s[:half - 1]
    return s


def _open_serato_ro() -> sqlite3.Connection:
    con = sqlite3.connect(f"file:{SERATO_MASTER_DB}?mode=ro", uri=True, timeout=1.5)
    con.execute("PRAGMA query_only = ON")
    con.execute("PRAGMA busy_timeout = 1200")
    return con


def _init_cache_db(path: Path) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with sqlite3.connect(path) as con:
        con.execute(
            """
            CREATE TABLE IF NOT EXISTS audio_features (
                path TEXT PRIMARY KEY,
                file_size INTEGER NOT NULL,
                mtime INTEGER NOT NULL,
                duration_sec REAL NOT NULL,
                lufs REAL NOT NULL,
                energy INTEGER NOT NULL,
                vibe_json TEXT NOT NULL,
                cue_count INTEGER NOT NULL,
                loop_count INTEGER NOT NULL,
                cue_summary TEXT NOT NULL,
                tag_bpm REAL,
                tag_key TEXT,
                updated_at REAL NOT NULL
            )
            """
        )
        con.commit()


def _extract_vibe_profile(path: Path, fallback_bpm: float) -> dict[str, Any]:
    """Compute lightweight 12-dim normalized spectral/groove vector, energy 1..10, and cue summary."""
    cue_count = 0
    loop_count = 0
    cue_summary = ""
    tag_bpm: float | None = None
    tag_key = ""

    if path.suffix.lower() in TAGGED_EXTS:
        try:
            meta = read_track_metadata(path)
            cue_count = len(meta.existing_cues)
            loop_count = len(meta.existing_loops)
            tag_key = meta.key_raw or ""
            if meta.beatgrid is not None:
                tag_bpm = round(meta.beatgrid.primary_bpm, 2)
            elif meta.bpm_tag is not None:
                tag_bpm = round(meta.bpm_tag, 2)
            highlights = [
                c.label for c in meta.existing_cues
                if c.label and (c.label.startswith("MIX") or c.label.startswith("VOCAL") or c.label.startswith("OUT"))
            ]
            cue_summary = " · ".join(highlights[:3])
        except Exception:
            pass

    y = decode_audio(path, FAST_SR, channels=1)
    duration = len(y) / FAST_SR if len(y) else 0.0
    if len(y) < FAST_SR * 2:
        vec = [0.0] * VECTOR_DIM
        return {
            "duration_sec": round(duration, 2),
            "lufs": -24.0,
            "energy": 4,
            "vibe": vec,
            "cue_count": cue_count,
            "loop_count": loop_count,
            "cue_summary": cue_summary,
            "tag_bpm": tag_bpm,
            "tag_key": tag_key,
        }

    # Sample up to 64 evenly distributed frames across the core 10%..90% body
    start = int(len(y) * 0.08)
    end = max(start + 4096, int(len(y) * 0.92))
    body = y[start:end]
    n_fft = 2048
    n_frames = min(64, max(8, (len(body) - n_fft) // n_fft))
    hop = max(1, (len(body) - n_fft) // n_frames)
    win = np.hanning(n_fft)
    freqs = np.fft.rfftfreq(n_fft, d=1.0 / FAST_SR)

    # 8 perceptually spaced log bands spanning 35 Hz .. 7800 Hz
    edges = [35, 80, 150, 300, 650, 1400, 2800, 5000, 7800]
    masks = [(freqs >= lo) & (freqs < hi) for lo, hi in zip(edges[:-1], edges[1:])]

    band_mat = np.zeros((n_frames, len(masks)), dtype=np.float64)
    flat_vals = np.zeros(n_frames, dtype=np.float64)
    cent_vals = np.zeros(n_frames, dtype=np.float64)
    rms_vals = np.zeros(n_frames, dtype=np.float64)

    for i in range(n_frames):
        seg = body[i * hop:i * hop + n_fft]
        if len(seg) < n_fft:
            break
        rms_vals[i] = float(np.sqrt(np.mean(seg * seg) + 1e-12))
        mag = np.abs(np.fft.rfft(seg * win))
        pwr = mag * mag + 1e-12
        for bi, m in enumerate(masks):
            band_mat[i, bi] = float(np.sqrt(np.mean(pwr[m])))
        mid_p = pwr[(freqs >= 250) & (freqs <= 4000)]
        flat_vals[i] = float(np.exp(np.mean(np.log(mid_p))) / np.mean(mid_p))
        cent_vals[i] = float(np.sum(freqs * mag) / (np.sum(mag) + 1e-9)) / (FAST_SR * 0.5)

    active = rms_vals > (0.12 * float(np.max(rms_vals)))
    if not np.any(active):
        active[:] = True

    active_rms = rms_vals[active]
    rms_p80 = float(np.percentile(active_rms, 80))
    # Approximate integrated loudness fast without full BS.1770 overhead across 1200 files
    approx_lufs = float(20.0 * math.log10(max(rms_p80, 1e-6)) - 0.6)

    low_env = band_mat[active, 0] + band_mat[active, 1]
    kick_drive = float(np.std(low_env) + 0.5 * (np.percentile(low_env, 90) - np.median(low_env)))
    high_lvl = float(np.percentile(band_mat[active, 6] + band_mat[active, 7], 80))

    bpm = tag_bpm or fallback_bpm or 120.0
    eff_bpm = bpm * 2.0 if bpm < 84.0 else (bpm * 0.5 if bpm > 158.0 else bpm)
    loud_n = float(np.clip((approx_lufs + 16.0) / 8.5, 0.0, 1.0))
    kick_n = float(np.clip((kick_drive / max(rms_p80, 1e-6) - 0.15) / 1.4, 0.0, 1.0))
    bright_n = float(np.clip((high_lvl / max(rms_p80, 1e-6) - 0.05) / 1.0, 0.0, 1.0))
    tempo_n = float(np.clip((eff_bpm - 88.0) / 44.0, 0.0, 1.0))
    energy = int(np.clip(round(1.0 + (0.36 * loud_n + 0.30 * kick_n + 0.12 * bright_n + 0.22 * tempo_n) * 9.0), 1, 10))

    # Mean normalized log spectrum (8 dims) + brightness, flatness, punch, dynamic spread (4 dims)
    mean_bands = np.log1p(np.mean(band_mat[active], axis=0) * 25.0)
    b_norm = mean_bands - float(np.mean(mean_bands))
    b_std = float(np.linalg.norm(b_norm)) + 1e-8
    b_unit = b_norm / b_std
    extras = np.array([
        float(np.mean(cent_vals[active])) * 2.0 - 0.5,
        float(np.mean(flat_vals[active])) * 2.5 - 0.3,
        kick_n - 0.5,
        float(np.std(active_rms) / max(float(np.mean(active_rms)), 1e-6)) - 0.4,
    ], dtype=np.float64) * 0.55
    vec = np.concatenate([b_unit, extras])
    vec = vec / (float(np.linalg.norm(vec)) + 1e-8)

    return {
        "duration_sec": round(duration, 2),
        "lufs": round(approx_lufs, 1),
        "energy": energy,
        "vibe": [round(float(x), 4) for x in vec],
        "cue_count": cue_count,
        "loop_count": loop_count,
        "cue_summary": cue_summary,
        "tag_bpm": tag_bpm,
        "tag_key": tag_key,
    }


def _load_audit_warnings() -> dict[str, list[str]]:
    """Parse generated `serato-prep audit` Markdown reports for quick warning pills."""
    warns: dict[str, list[str]] = {}
    if not REPORTS_DIR.is_dir():
        return warns
    row_re = re.compile(r"^\|\s*\d+\s*\|\s*([^|]+?)\s*\|(?:[^|]*\|){6}\s*([^|]+?)\s*\|$")
    for md_file in REPORTS_DIR.glob("audit_*.md"):
        try:
            for line in md_file.read_text(encoding="utf-8", errors="ignore").splitlines():
                m = row_re.match(line)
                if not m:
                    continue
                fname = m.group(1).strip()
                tags = [t.strip() for t in m.group(2).split(",") if t.strip()]
                short = []
                for t in tags:
                    if t.startswith("CLIP"):
                        short.append(t)
                    elif t.startswith("LOW_CUTOFF"):
                        short.append("16kHz")
                    elif t.startswith("TAIL_SIL"):
                        short.append("SILENCE")
                    elif t.startswith("HALF_DBL"):
                        short.append("×2/÷2?")
                if short:
                    warns[fname] = short
        except OSError:
            continue
    return warns


@dataclass
class TrackRecord:
    path: str
    file_name: str
    title: str
    artist: str
    genre: str
    bpm: float
    key_raw: str
    camelot: Camelot | None
    duration_sec: float
    time_added: float
    mtime: float
    file_size: int
    play_count: int
    crates: list[str]
    folder: str
    in_serato: bool
    is_new_live: bool
    energy: int | None
    lufs: float | None
    vibe: np.ndarray | None
    cue_count: int
    loop_count: int
    cue_summary: str
    warnings: list[str]

    def to_public(self) -> dict[str, Any]:
        return {
            "path": self.path,
            "file_name": self.file_name,
            "title": self.title,
            "artist": self.artist,
            "genre": self.genre,
            "bpm": round(self.bpm, 1) if self.bpm else 0.0,
            "key": self.key_raw,
            "camelot": fmt_camelot(self.camelot),
            "camelot_num": self.camelot[0] if self.camelot else 0,
            "camelot_mode": self.camelot[1] if self.camelot else "",
            "duration_sec": round(self.duration_sec, 1),
            "time_added": self.time_added,
            "play_count": self.play_count,
            "crates": self.crates,
            "folder": self.folder,
            "in_serato": self.in_serato,
            "is_new_live": self.is_new_live,
            "energy": self.energy or 0,
            "lufs": self.lufs,
            "cue_count": self.cue_count,
            "loop_count": self.loop_count,
            "cue_summary": self.cue_summary,
            "warnings": self.warnings,
        }


class CopilotEngine:
    """Thread-safe live library state, session history transition graph, and watcher."""

    def __init__(self) -> None:
        _init_cache_db(CACHE_DB)
        self._lock = threading.RLock()
        self._stop = threading.Event()
        self.tracks: dict[str, TrackRecord] = {}
        self.crates: list[dict[str, Any]] = []
        self.genres: list[str] = []
        self.decks: dict[str, dict[str, Any]] = {}
        self.latest_deck: str = "1"
        self.current_session_id: int | None = None
        self.session_entries: list[dict[str, Any]] = []
        self.session_played_paths: set[str] = set()
        self.sessions_count: int = 0
        self.history_total: int = 0
        self.direct_transitions: dict[tuple[str, str], int] = {}
        self.pair_cooccur: dict[tuple[str, str], int] = {}
        self._initial_disk_paths: set[str] | None = None
        self.live_new_paths: list[tuple[float, str]] = []
        self.unread_new_count: int = 0
        self.last_event: str = "Инициализация…"
        self.last_serato_sig: tuple[int, int, int, int] = (0, 0, 0, 0)
        self.last_crates_sig: int = 0
        self.last_disk_scan: float = 0.0
        self._index_queue: list[str] = []
        self.indexer_active: bool = False
        self.prep_busy: set[str] = set()
        self._audit_warnings: dict[str, list[str]] = {}
        self.started_at = time.time()

        self.refresh_all(initial=True)
        self._watcher_thread = threading.Thread(target=self._watch_loop, name="serato-watcher", daemon=True)
        self._watcher_thread.start()
        self._indexer_thread = threading.Thread(target=self._index_loop, name="audio-indexer", daemon=True)
        self._indexer_thread.start()

    def stop(self) -> None:
        self._stop.set()

    def has_track(self, path_str: str) -> bool:
        with self._lock:
            return path_str in self.tracks

    def _serato_sig(self) -> tuple[int, int, int, int]:
        def _st(p: Path) -> tuple[int, int]:
            try:
                s = p.stat()
                return (s.st_mtime_ns, s.st_size)
            except OSError:
                return (0, 0)
        return (*_st(SERATO_MASTER_DB), *_st(SERATO_MASTER_WAL))

    def _crates_sig(self) -> int:
        acc = 0
        for cp in list_crates(SUBCRATES_DIR):
            try:
                st = cp.stat()
                acc ^= hash((cp.name, st.st_mtime_ns, st.st_size))
            except OSError:
                pass
        return acc

    def _load_feature_cache(self) -> dict[str, tuple[int, int, dict[str, Any]]]:
        out: dict[str, tuple[int, int, dict[str, Any]]] = {}
        with sqlite3.connect(CACHE_DB) as con:
            for row in con.execute(
                "SELECT path, file_size, mtime, duration_sec, lufs, energy, vibe_json, cue_count, loop_count, cue_summary, tag_bpm, tag_key FROM audio_features"
            ):
                p, fsz, mt, dur, lufs, en, vj, cc, lc, cs, tb, tk = row
                vec = np.array(json.loads(vj), dtype=np.float64)
                out[p] = (
                    fsz,
                    mt,
                    {
                        "duration_sec": dur,
                        "lufs": lufs,
                        "energy": en,
                        "vibe": vec if vec.size == VECTOR_DIM else None,
                        "cue_count": cc,
                        "loop_count": lc,
                        "cue_summary": cs,
                        "tag_bpm": tb,
                        "tag_key": tk or "",
                    },
                )
        return out

    def refresh_all(self, initial: bool = False) -> None:
        self._audit_warnings = _load_audit_warnings()
        cached = self._load_feature_cache()

        # 1. Read crates
        crate_map: dict[str, list[str]] = defaultdict(list)
        crates_info: list[dict[str, Any]] = []
        for cp in list_crates(SUBCRATES_DIR):
            label = cp.stem.strip()
            try:
                ctracks = read_crate_tracks(cp)
            except OSError:
                continue
            valid = 0
            for tp in ctracks:
                if tp.is_file():
                    np_str = _norm_path(tp)
                    if label not in crate_map[np_str]:
                        crate_map[np_str].append(label)
                    valid += 1
            if valid > 0:
                crates_info.append({"name": label, "raw_name": cp.stem, "count": valid})

        # 2. Read assets + history strictly READ-ONLY from Serato 4 master.sqlite
        serato_assets: dict[str, dict[str, Any]] = {}
        if SERATO_MASTER_DB.is_file():
            try:
                con = _open_serato_ro()
                try:
                    for row in con.execute(
                        """
                        SELECT portable_id, file_name, name, artist, genre, bpm, key,
                               length_sec, time_added, dj_play_count, is_missing
                        FROM asset
                        WHERE portable_id IS NOT NULL AND portable_id != ''
                        """
                    ):
                        pid, fname, title, artist, genre, bpm, key, length_sec, tadd, pcnt, missing = row
                        if missing:
                            continue
                        resolved = _resolve_portable_path(pid)
                        if resolved is None or resolved.suffix.lower() not in AUDIO_EXTS:
                            continue
                        np_str = _norm_path(resolved)
                        prev = serato_assets.get(np_str)
                        score = (1 if bpm else 0) + (1 if key else 0) + (1 if title else 0) + (1 if genre else 0)
                        if prev is None or score >= prev["_score"]:
                            serato_assets[np_str] = {
                                "path": resolved,
                                "file_name": fname or resolved.name,
                                "title": (title or "").strip(),
                                "artist": (artist or "").strip(),
                                "genre": (genre or "").strip(),
                                "bpm": float(bpm) if bpm and float(bpm) > 0 else 0.0,
                                "key": (key or "").strip(),
                                "length_sec": float(length_sec) if length_sec else 0.0,
                                "time_added": float(tadd) if tadd else 0.0,
                                "play_count": int(pcnt) if pcnt else 0,
                                "_score": score,
                            }
                finally:
                    con.close()
            except sqlite3.Error:
                pass

        # 3. Scan disk WATCH_ROOT so brand-new tracks appear even before importing to Serato
        disk_paths: set[str] = set()
        if WATCH_ROOT.is_dir():
            for root, dirs, files in os.walk(WATCH_ROOT):
                dirs[:] = [d for d in dirs if not d.startswith(".")]
                for fn in files:
                    if fn.startswith("."):
                        continue
                    ext = os.path.splitext(fn)[1].lower()
                    if ext not in AUDIO_EXTS:
                        continue
                    disk_paths.add(_norm_path(Path(root) / fn))

        now = time.time()
        all_paths = set(serato_assets.keys()) | disk_paths
        newly_detected: list[str] = []
        with self._lock:
            if self._initial_disk_paths is None:
                self._initial_disk_paths = set(all_paths)
            elif not initial:
                added = sorted(all_paths - self._initial_disk_paths)
                for ap in added:
                    self._initial_disk_paths.add(ap)
                    self.live_new_paths.insert(0, (now, ap))
                    newly_detected.append(ap)
                if added:
                    self.unread_new_count += len(added)
                    self.last_event = f"Новый трек: {Path(added[0]).name}" if len(added) == 1 else f"Добавлено новых треков: {len(added)}"
            live_set = {p for _, p in self.live_new_paths}

        new_tracks: dict[str, TrackRecord] = {}
        queue: list[str] = []
        genre_counter: Counter[str] = Counter()
        for np_str in all_paths:
            p = Path(np_str)
            try:
                st = p.stat()
            except OSError:
                continue
            sa = serato_assets.get(np_str)
            cf_entry = cached.get(np_str)
            cf = cf_entry[2] if (cf_entry and cf_entry[0] == st.st_size and cf_entry[1] == int(st.st_mtime)) else None
            if cf is None:
                queue.append(np_str)

            stem = p.stem
            if sa and sa["title"]:
                title = _clean_tag(sa["title"])
                artist = _clean_tag(sa["artist"])
            elif " - " in stem:
                artist, title = [x.strip() for x in stem.split(" - ", 1)]
            else:
                artist, title = "", stem

            bpm = (sa["bpm"] if sa and sa["bpm"] > 0 else 0.0) or (cf["tag_bpm"] if cf and cf["tag_bpm"] else 0.0)
            key_raw = (sa["key"] if sa and sa["key"] else "") or (cf["tag_key"] if cf and cf["tag_key"] else "")
            genre = sa["genre"] if sa else ""
            if genre:
                genre_counter[genre] += 1
            dur = (sa["length_sec"] if sa and sa["length_sec"] > 0 else 0.0) or (cf["duration_sec"] if cf else 0.0)
            t_added = max(sa["time_added"] if sa else 0.0, st.st_mtime)
            # Some imported MP3s carry bogus future timestamps; prefer mtime if > now + 1 day
            if t_added > now + 86400:
                t_added = st.st_mtime

            new_tracks[np_str] = TrackRecord(
                path=np_str,
                file_name=p.name,
                title=title,
                artist=artist,
                genre=genre,
                bpm=bpm,
                key_raw=key_raw,
                camelot=to_camelot(key_raw),
                duration_sec=dur,
                time_added=t_added,
                mtime=st.st_mtime,
                file_size=st.st_size,
                play_count=sa["play_count"] if sa else 0,
                crates=crate_map.get(np_str, []),
                folder=p.parent.name.strip(),
                in_serato=sa is not None,
                is_new_live=np_str in live_set,
                energy=cf["energy"] if cf else None,
                lufs=cf["lufs"] if cf else None,
                vibe=cf["vibe"] if cf else None,
                cue_count=cf["cue_count"] if cf else 0,
                loop_count=cf["loop_count"] if cf else 0,
                cue_summary=cf["cue_summary"] if cf else "",
                warnings=self._audit_warnings.get(p.name, []),
            )

        # Prioritize newly detected & recently added files in the background indexer
        queue.sort(key=lambda s: (0 if s in live_set else 1, -new_tracks[s].mtime))

        with self._lock:
            self.tracks = new_tracks
            self.crates = crates_info
            self.genres = [g for g, cnt in genre_counter.most_common(40) if cnt >= 2]
            self._index_queue = queue
            self.last_crates_sig = self._crates_sig()
            self.last_disk_scan = now

        self.refresh_history(announce=not initial and not newly_detected)

    def refresh_history(self, announce: bool = True) -> None:
        if not SERATO_MASTER_DB.is_file():
            return
        try:
            con = _open_serato_ro()
            try:
                sessions_count = int(con.execute("SELECT COUNT(*) FROM history_session").fetchone()[0])
                latest_row = con.execute("SELECT MAX(session_id) FROM history_entry").fetchone()
                latest_sid = int(latest_row[0]) if latest_row and latest_row[0] is not None else None
                rows = con.execute(
                    """
                    SELECT id, session_id, portable_id, name, artist, bpm, key, deck, start_time, end_time, played
                    FROM history_entry
                    WHERE portable_id IS NOT NULL AND portable_id != ''
                    ORDER BY session_id ASC, id ASC
                    """
                ).fetchall()
            finally:
                con.close()
        except sqlite3.Error:
            return

        by_session: dict[int, list[str]] = defaultdict(list)
        decks: dict[str, dict[str, Any]] = {}
        latest_deck = self.latest_deck
        latest_entry_id = -1
        session_entries: list[dict[str, Any]] = []
        session_played: set[str] = set()

        with self._lock:
            known_tracks = self.tracks

        for eid, sid, pid, name, artist, bpm, key, deck, stime, etime, played in rows:
            rel = pid.lstrip("/")
            np_str = _norm_path(Path("/") / rel)
            if np_str not in known_tracks:
                t7_str = _norm_path(Path("/Volumes/T7") / rel)
                if t7_str in known_tracks:
                    np_str = t7_str

            seq = by_session[sid]
            if not seq or seq[-1] != np_str:
                seq.append(np_str)

            if sid == latest_sid:
                dk = str(deck or "1")
                tr = known_tracks.get(np_str)
                base_bpm = tr.bpm if tr and tr.bpm > 0 else (float(bpm) if bpm else 0.0)
                live_bpm = float(bpm) if bpm and float(bpm) > 0 else base_bpm
                if base_bpm > 0 and abs(live_bpm - base_bpm) / base_bpm > 0.16:
                    # Ignore momentary pitch/double-time jumps from history snapshot
                    live_bpm = base_bpm
                entry_obj = {
                    "id": eid,
                    "path": np_str,
                    "title": tr.title if tr else (name or Path(np_str).stem),
                    "artist": tr.artist if tr else (artist or ""),
                    "bpm": round(base_bpm, 1),
                    "live_bpm": round(live_bpm, 1),
                    "key": tr.key_raw if tr else (key or ""),
                    "camelot": fmt_camelot(tr.camelot if tr else to_camelot(key or "")),
                    "energy": tr.energy if (tr and tr.energy) else 0,
                    "deck": dk,
                    "active": etime == -1,
                    "start_time": stime,
                    "played": bool(played),
                    "cue_count": tr.cue_count if tr else 0,
                }
                if dk in ("1", "2", "3", "4"):
                    decks[dk] = entry_obj
                    if eid > latest_entry_id:
                        latest_entry_id = eid
                        latest_deck = dk
                session_played.add(np_str)
                if not session_entries or session_entries[0]["path"] != np_str or session_entries[0]["deck"] != dk:
                    session_entries.insert(0, entry_obj)

        direct: Counter[tuple[str, str]] = Counter()
        cooccur: Counter[tuple[str, str]] = Counter()
        for seq in by_session.values():
            for i in range(len(seq) - 1):
                a, b = seq[i], seq[i + 1]
                if a != b:
                    direct[(a, b)] += 1
                    pair = (a, b) if a < b else (b, a)
                    cooccur[pair] += 1
                if i + 2 < len(seq) and seq[i] != seq[i + 2]:
                    c = seq[i + 2]
                    pair2 = (a, c) if a < c else (c, a)
                    cooccur[pair2] += 1

        with self._lock:
            prev_active = self.decks.get(self.latest_deck, {}).get("path")
            self.decks = decks
            self.latest_deck = latest_deck
            self.current_session_id = latest_sid
            self.session_entries = session_entries[:80]
            self.session_played_paths = session_played
            self.sessions_count = sessions_count
            self.history_total = len(rows)
            self.direct_transitions = dict(direct)
            self.pair_cooccur = dict(cooccur)
            self.last_serato_sig = self._serato_sig()
            cur_active = decks.get(latest_deck, {})
            if announce and cur_active.get("path") and cur_active.get("path") != prev_active:
                self.last_event = f"Deck {latest_deck}: {cur_active.get('title', '')}"
            elif not self.last_event or self.last_event == "Инициализация…":
                self.last_event = f"Подключено к Serato · сессия #{latest_sid}" if latest_sid else "Библиотека готова"

    def _watch_loop(self) -> None:
        while not self._stop.wait(1.2):
            now = time.time()
            try:
                csig = self._crates_sig()
                if csig != self.last_crates_sig or (now - self.last_disk_scan) >= 3.5:
                    self.refresh_all(initial=False)
                elif self._serato_sig() != self.last_serato_sig:
                    self.refresh_history(announce=True)
            except Exception:
                continue

    def _index_loop(self) -> None:
        while not self._stop.is_set():
            with self._lock:
                next_path = self._index_queue.pop(0) if self._index_queue else None
                self.indexer_active = next_path is not None
            if next_path is None:
                self._stop.wait(1.0)
                continue
            p = Path(next_path)
            try:
                st = p.stat()
                with self._lock:
                    rec = self.tracks.get(next_path)
                    fb_bpm = rec.bpm if rec else 120.0
                prof = _extract_vibe_profile(p, fb_bpm)
                with sqlite3.connect(CACHE_DB, timeout=5.0) as con:
                    con.execute(
                        """
                        INSERT OR REPLACE INTO audio_features
                        (path, file_size, mtime, duration_sec, lufs, energy, vibe_json, cue_count, loop_count, cue_summary, tag_bpm, tag_key, updated_at)
                        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                        """,
                        (
                            next_path,
                            st.st_size,
                            int(st.st_mtime),
                            prof["duration_sec"],
                            prof["lufs"],
                            prof["energy"],
                            json.dumps(prof["vibe"]),
                            prof["cue_count"],
                            prof["loop_count"],
                            prof["cue_summary"],
                            prof["tag_bpm"],
                            prof["tag_key"],
                            time.time(),
                        ),
                    )
                    con.commit()
                vec = np.array(prof["vibe"], dtype=np.float64)
                with self._lock:
                    cur = self.tracks.get(next_path)
                    if cur is not None:
                        cur.energy = prof["energy"]
                        cur.lufs = prof["lufs"]
                        cur.vibe = vec
                        cur.cue_count = prof["cue_count"]
                        cur.loop_count = prof["loop_count"]
                        cur.cue_summary = prof["cue_summary"]
                        if cur.duration_sec <= 0:
                            cur.duration_sec = prof["duration_sec"]
                        if cur.bpm <= 0 and prof["tag_bpm"]:
                            cur.bpm = prof["tag_bpm"]
                        if not cur.key_raw and prof["tag_key"]:
                            cur.key_raw = prof["tag_key"]
                            cur.camelot = to_camelot(cur.key_raw)
                        for dk_obj in self.decks.values():
                            if dk_obj["path"] == next_path:
                                dk_obj["energy"] = cur.energy
                                dk_obj["cue_count"] = cur.cue_count
            except Exception:
                pass
            # Gentle throttle so Serato real-time audio never feels contention
            time.sleep(0.04)

    def get_state(self) -> dict[str, Any]:
        with self._lock:
            indexed = sum(1 for t in self.tracks.values() if t.vibe is not None)
            return {
                "decks": self.decks,
                "latest_deck": self.latest_deck,
                "session_id": self.current_session_id,
                "session_played_count": len(self.session_played_paths),
                "total_tracks": len(self.tracks),
                "indexed_tracks": indexed,
                "indexer_active": self.indexer_active,
                "sessions_count": self.sessions_count,
                "transitions_count": len(self.direct_transitions),
                "history_total": self.history_total,
                "unread_new_count": self.unread_new_count,
                "live_new_count": len(self.live_new_paths),
                "last_event": self.last_event,
                "crates": self.crates,
                "genres": self.genres,
                "prep_busy": sorted(self.prep_busy),
                "serato_db_present": SERATO_MASTER_DB.is_file(),
            }

    def recommend(
        self,
        seed_path: str | None = None,
        crate: str = "",
        genre: str = "",
        energy_dir: str = "hold",
        bpm_pct: float = 8.0,
        allow_double_time: bool = True,
        harmonic_only: bool = False,
        hide_played: bool = True,
        query: str = "",
        pin_path: str | None = None,
        limit: int = 45,
    ) -> dict[str, Any]:
        with self._lock:
            resolved_seed = seed_path or self.decks.get(self.latest_deck, {}).get("path")
            seed = self.tracks.get(resolved_seed) if resolved_seed else None
            pin = self.tracks.get(pin_path) if pin_path else None
            if seed is None and self.tracks:
                seed = max(self.tracks.values(), key=lambda t: t.time_added)
            if seed is None:
                return {"seed": None, "items": []}

            seed_bpm = seed.bpm if seed.bpm > 0 else 120.0
            seed_energy = float(seed.energy if seed.energy else 6)
            target_e = seed_energy + (1.6 if energy_dir == "up" else (-1.6 if energy_dir == "down" else 0.0))
            target_e = float(np.clip(target_e, 1.0, 10.0))
            seed_artist_low = seed.artist.lower().strip()
            seed_crates = set(seed.crates)
            q_low = query.strip().lower()

            scored: list[tuple[float, dict[str, Any]]] = []
            for cand in self.tracks.values():
                if cand.path == seed.path:
                    continue
                if hide_played and cand.path in self.session_played_paths:
                    continue
                if crate and crate not in cand.crates:
                    continue
                if genre and cand.genre.lower() != genre.lower():
                    continue
                if q_low and q_low not in f"{cand.artist} {cand.title} {cand.file_name} {cand.genre} {fmt_camelot(cand.camelot)}".lower():
                    continue

                # BPM delta (respecting optional half/double-time bridges)
                if cand.bpm > 0 and seed_bpm > 0:
                    opts = [((cand.bpm - seed_bpm) / seed_bpm * 100.0, "")]
                    if allow_double_time:
                        opts.append(((cand.bpm * 2.0 - seed_bpm) / seed_bpm * 100.0, "×2"))
                        opts.append(((cand.bpm * 0.5 - seed_bpm) / seed_bpm * 100.0, "÷2"))
                    delta_pct, bridge_tag = min(opts, key=lambda x: abs(x[0]))
                    abs_pct = abs(delta_pct)
                    if bpm_pct > 0 and abs_pct > bpm_pct:
                        continue
                    bpm_score = max(0.0, 28.0 * (1.0 - abs_pct / max(bpm_pct if bpm_pct > 0 else 16.0, 4.0) * 0.85))
                    if bridge_tag:
                        bpm_score -= 1.8
                else:
                    delta_pct, bridge_tag, bpm_score = 0.0, "", 6.0

                # Harmonic Camelot compatibility
                h_cost, h_label = harmonic_cost(seed.camelot, cand.camelot)
                if harmonic_only and h_label not in ("exact", "+1/-1", "rel A/B", "+2 boost", "energy +1st"):
                    continue
                harm_map = {
                    "exact": 30.0,
                    "+1/-1": 27.5,
                    "rel A/B": 26.0,
                    "+2 boost": 21.0,
                    "energy +1st": 18.5,
                    "2-step": 10.5,
                    "?": 11.0,
                }
                harm_score = harm_map.get(h_label, max(0.0, 6.0 - h_cost))

                # Energy alignment
                cand_e = float(cand.energy if cand.energy else 6)
                e_diff = abs(cand_e - target_e)
                e_score = max(0.0, 16.0 - e_diff * 4.2)

                # Personal Serato transition graph
                fwd = self.direct_transitions.get((seed.path, cand.path), 0)
                rev = self.direct_transitions.get((cand.path, seed.path), 0)
                pair = (seed.path, cand.path) if seed.path < cand.path else (cand.path, seed.path)
                co = self.pair_cooccur.get(pair, 0)
                hist_score = min(14.0, fwd * 8.0 + rev * 4.0 + co * 2.0)

                # Spectral vibe cosine similarity (blended with pinned anchor if set)
                vibe_sim = 0.0
                if seed.vibe is not None and cand.vibe is not None:
                    vibe_sim = float(np.dot(seed.vibe, cand.vibe))
                    if pin is not None and pin.vibe is not None:
                        vibe_sim = 0.55 * vibe_sim + 0.45 * float(np.dot(pin.vibe, cand.vibe))
                    vibe_score = float(np.clip((vibe_sim + 0.2) / 1.15, 0.0, 1.0)) * 14.0
                else:
                    vibe_score = 5.5

                # Genre & crate affinity
                ctx_score = 0.0
                if seed.genre and cand.genre and seed.genre.lower() == cand.genre.lower():
                    ctx_score += 4.5
                if seed_crates and (seed_crates & set(cand.crates)):
                    ctx_score += 3.5
                if pin is not None and pin.path != cand.path:
                    if set(pin.crates) & set(cand.crates):
                        ctx_score += 2.5
                    if pin.genre and cand.genre and pin.genre.lower() == cand.genre.lower():
                        ctx_score += 2.5

                # Avoid spamming same artist consecutively unless it's clearly strong
                same_artist_pen = 6.0 if (seed_artist_low and seed_artist_low == cand.artist.lower().strip()) else 0.0

                raw_total = harm_score + bpm_score + e_score + hist_score + vibe_score + ctx_score - same_artist_pen
                match_pct = int(np.clip(round((raw_total / 96.0) * 100.0), 1, 99))

                reasons: list[str] = []
                if fwd > 0:
                    reasons.append(f"Твой переход ×{fwd}")
                elif rev > 0:
                    reasons.append(f"Связка ×{rev}")
                elif co > 0:
                    reasons.append("Из одного сета")
                if h_label in ("exact", "+1/-1", "rel A/B", "+2 boost", "energy +1st"):
                    reasons.append(h_label)
                if bridge_tag:
                    reasons.append(f"мост {bridge_tag}")
                if vibe_sim >= 0.72:
                    reasons.append("близкий вайб")
                if cand.is_new_live:
                    reasons.append("NEW")

                item = cand.to_public()
                item.update({
                    "match_pct": match_pct,
                    "bpm_delta_pct": round(delta_pct, 1),
                    "bridge": bridge_tag,
                    "harmonic": h_label,
                    "played_in_session": cand.path in self.session_played_paths,
                    "reasons": reasons[:3],
                })
                scored.append((raw_total, item))

            scored.sort(key=lambda x: x[0], reverse=True)
            deduped: list[dict[str, Any]] = []
            seen_keys: set[tuple[str, str]] = {
                (seed.artist.lower().strip(), seed.title.lower().strip())
            } if seed.title.strip() else set()
            for _, it in scored:
                sig = (it["artist"].lower().strip(), it["title"].lower().strip())
                if sig[1] and sig in seen_keys:
                    continue
                if sig[1]:
                    seen_keys.add(sig)
                deduped.append(it)
            return {
                "seed": seed.to_public(),
                "pin": pin.to_public() if pin else None,
                "target_energy": round(target_e, 1),
                "total_matches": len(deduped),
                "items": deduped[:limit],
            }

    def get_new_tracks(self, limit: int = 60) -> list[dict[str, Any]]:
        with self._lock:
            rows = sorted(
                self.tracks.values(),
                key=lambda t: (0 if t.is_new_live else 1, -t.time_added),
            )[:limit]
            return [r.to_public() for r in rows]

    def mark_new_seen(self) -> None:
        with self._lock:
            self.unread_new_count = 0

    def search_tracks(self, query: str, limit: int = 30) -> list[dict[str, Any]]:
        q = query.strip().lower()
        with self._lock:
            pool = list(self.tracks.values())
            if q:
                tokens = q.split()
                pool = [
                    t for t in pool
                    if all(tok in f"{t.artist} {t.title} {t.file_name} {t.genre} {fmt_camelot(t.camelot)} {' '.join(t.crates)}".lower() for tok in tokens)
                ]
            pool.sort(key=lambda t: (-t.play_count, -t.time_added))
            return [t.to_public() for t in pool[:limit]]

    def prep_single_track(self, path_str: str) -> tuple[bool, str]:
        p = Path(path_str)
        if not p.is_file() or p.suffix.lower() not in TAGGED_EXTS:
            return False, "Поддерживаются только существующие .mp3 / .m4a"
        with self._lock:
            for dk, info in self.decks.items():
                if info.get("path") == path_str and info.get("active"):
                    return False, f"Трек сейчас на Deck {dk} в Serato — сними с деки перед записью"
            if path_str in self.prep_busy:
                return False, "Разметка этого трека уже идёт"
            self.prep_busy.add(path_str)

        def _run() -> None:
            try:
                from serato_prep.analyzer import plan_track
                from serato_prep.tags import BACKUP_DIR, write_track_markers
                import base64
                from datetime import datetime

                meta = read_track_metadata(p)
                if meta.beatgrid is None:
                    with self._lock:
                        self.last_event = f"Нет BeatGrid: сначала проанализируй {p.name} в Serato"
                    return
                plan = plan_track(p, meta, preset_name="auto", mode="fast", cue_count=8, enable_loops=True, skip_existing=False)
                BACKUP_DIR.mkdir(parents=True, exist_ok=True)
                bfile = BACKUP_DIR / f"single_{datetime.now().strftime('%Y%m%d_%H%M%S')}_{p.stem[:24]}.json"
                bfile.write_text(json.dumps({
                    "created_at": datetime.now().isoformat(),
                    "target": p.name,
                    "files": [{
                        "path": str(p),
                        "ext": meta.ext,
                        "raw_m1": base64.b64encode(meta.raw_markers1).decode("ascii") if meta.raw_markers1 else None,
                        "raw_m2": base64.b64encode(meta.raw_markers2).decode("ascii") if meta.raw_markers2 else None,
                    }],
                }, ensure_ascii=False), encoding="utf-8")
                write_track_markers(p, plan.cues, plan.loops, meta)
                with self._lock:
                    self._index_queue.insert(0, path_str)
                    self.last_event = f"Размечено 8 cue + 2 loop: {p.name} (перезагрузи трек на деку)"
            except Exception as exc:
                with self._lock:
                    self.last_event = f"Ошибка разметки {p.name}: {exc}"
            finally:
                with self._lock:
                    self.prep_busy.discard(path_str)

        threading.Thread(target=_run, daemon=True).start()
        return True, "Запущена разметка 8 Hot Cue + 2 Saved Loops…"
