# ZEROUONE DJ Copilot — Local AI Recommendation Engine (SwiftUI + Python)

> **100% local, zero-subscription AI companion app for Serato DJ Pro 4 — reverse-engineered and vibecoded in days as a private alternative to commercial SaaS (`PulseDJ`).**

### Key Capabilities
- **Read-Only Live State Integration (`engine.py`):** Reads Serato DJ Pro 4's `master.sqlite` safely in read-only mode to detect active `Deck 1 / Deck 2` tracks without touching audio or DB locks
- **12-Dimensional Audio Embeddings & Similarity Search:** Computes and caches 12D timbral/vibe feature vectors (`copilot_cache.sqlite`) to match sonic texture across tracks
- **Personal Transition Graph & Multi-Factor Scoring (`1–99`):** Combines Camelot harmonic compatibility, BPM + half/double-time bridges (`×2` / `÷2`), energy curve direction (`↓ / = / ↑`), historical play transitions, and audio QA flags (`CLIP`, `16kHz`, `SILENCE`)
- **Native macOS SwiftUI Floating Window (`Sources/`):** Always-on-top dark UI with native drag-and-drop straight into Serato decks/crates and live folder watching

### Architecture
- `engine.py` — Core SQLite reader, 12D embedding extractor, transition graph & scoring engine
- `copilot_server.py` — Local REST API backend (`127.0.0.1:8791`)
- `Sources/` + `build_app.sh` — Native SwiftUI floating app bundle for macOS

### Quick Start
```bash
python3 copilot_server.py
# Optional (macOS): ./build_app.sh to compile SwiftUI .app
```
