"""Launch an isolated, offline-only local backend for the Android demo."""

import os
import secrets
import sys
from pathlib import Path


PROJECT_ROOT = Path(__file__).resolve().parents[1]
LOCAL_APP_DATA = Path(
    os.environ.get("LOCALAPPDATA", str(Path.home() / "AppData" / "Local"))
)
DEMO_ROOT = LOCAL_APP_DATA / "DocuLensDemo" / "data"

os.environ["DOCULENS_ROOT"] = str(DEMO_ROOT)
os.environ["DOCULENS_SKIP_DOTENV"] = "1"
os.environ["DOCULENS_OFFLINE_DEMO"] = "1"
os.environ["ENVIRONMENT"] = "demo"
os.environ["SECRET_KEY"] = secrets.token_urlsafe(48)
os.environ["STEGO_HMAC_KEY"] = secrets.token_urlsafe(48)
os.environ["HF_HUB_OFFLINE"] = "1"
os.environ["HF_DATASETS_OFFLINE"] = "1"
os.environ["TRANSFORMERS_OFFLINE"] = "1"

for credential_name in (
    "GEMINI_API_KEY",
    "GOOGLE_API_KEY",
    "GOOGLE_GENERATIVE_AI_API_KEY",
    "OPENAI_API_KEY",
    "ANTHROPIC_API_KEY",
):
    os.environ.pop(credential_name, None)

sys.path.insert(0, str(PROJECT_ROOT / "backend"))

import uvicorn


if __name__ == "__main__":
    print(f"Demo data root: {DEMO_ROOT}", flush=True)
    print("Model downloads and external AI API credentials are disabled.", flush=True)
    print("Listening on http://192.168.1.5:8001 (stop with Ctrl+C).", flush=True)
    uvicorn.run(
        "app.main:app",
        host="192.168.1.5",
        port=8001,
        workers=1,
    )
