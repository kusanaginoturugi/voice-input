"""Cohere Transcribe 2.0 Nano を whisper-server 互換の POST /inference で出す。

    uv run python server.py --port 7861

multipart の file（16kHz の wav が前提。違えば 16kHz モノラルに直す）を受け、
response_format=text ならテキストだけ、それ以外は {"text": ...} を返す。
language / prompt / vocabulary などほかのフィールドは無視する（Nano はカスタム語彙を持たない）。
"""
import argparse
import email.parser
import email.policy
import io
import json
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import numpy as np
import soundfile as sf
import torch
from transformers import AutoModelForSpeechSeq2Seq, AutoProcessor

MODEL = "CohereLabs/cohere-transcribe-2.0-nano"
RATE = 16000


def parse_multipart(content_type, body):
    message = email.parser.BytesParser(policy=email.policy.HTTP).parsebytes(
        b"Content-Type: " + content_type.encode() + b"\r\n\r\n" + body)
    fields = {}
    for part in message.iter_parts():
        name = part.get_param("name", header="content-disposition")
        if name:
            fields[name] = part.get_payload(decode=True) or b""
    return fields


def load_audio(data):
    audio, rate = sf.read(io.BytesIO(data), dtype="float32", always_2d=True)
    audio = audio.mean(axis=1)
    if rate != RATE:
        length = round(len(audio) * RATE / rate)
        audio = np.interp(np.linspace(0, len(audio) - 1, length), np.arange(len(audio)), audio).astype("float32")
    return audio


class Nano:
    def __init__(self, device):
        self.processor = AutoProcessor.from_pretrained(MODEL)
        self.model = AutoModelForSpeechSeq2Seq.from_pretrained(MODEL, device_map=device)
        self.lock = threading.Lock()

    def transcribe(self, audio):
        inputs = self.processor.apply_transcription_request(audio, language="ja").to(
            self.model.device, dtype=self.model.dtype)
        with self.lock, torch.inference_mode():
            outputs = self.model.generate(**inputs)
        text = self.processor.decode(outputs, skip_special_tokens=True,
                                     audio_chunk_index=inputs["audio_chunk_index"])[0]
        return " ".join(text.split())


def handler(nano):
    class Handler(BaseHTTPRequestHandler):
        def reply(self, status, body, kind):
            data = body.encode()
            self.send_response(status)
            self.send_header("Content-Type", kind)
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)

        def do_GET(self):
            self.reply(200, "ok\n", "text/plain; charset=utf-8") if self.path == "/health" else self.reply(404, "", "text/plain")

        def do_POST(self):
            if self.path != "/inference":
                return self.reply(404, "", "text/plain")
            body = self.rfile.read(int(self.headers.get("Content-Length", 0)))
            try:
                fields = parse_multipart(self.headers.get("Content-Type", ""), body)
                text = nano.transcribe(load_audio(fields["file"]))
            except Exception as error:  # noqa: BLE001 - the client falls back to the CPU on any failure
                return self.reply(500, json.dumps({"error": str(error)}), "application/json")
            if fields.get("response_format", b"").decode() == "text":
                self.reply(200, text + "\n", "text/plain; charset=utf-8")
            else:
                self.reply(200, json.dumps({"text": text}, ensure_ascii=False), "application/json")

        def log_message(self, *_):
            pass
    return Handler


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--host", default="127.0.0.1")
    ap.add_argument("--port", type=int, default=7861)
    ap.add_argument("--device", default="cuda" if torch.cuda.is_available() else "cpu")
    args = ap.parse_args()
    nano = Nano(args.device)
    nano.transcribe(np.zeros(RATE, dtype="float32"))  # warm up before taking requests
    print(f"listening on http://{args.host}:{args.port}/inference ({args.device})", flush=True)
    ThreadingHTTPServer((args.host, args.port), handler(nano)).serve_forever()


if __name__ == "__main__":
    main()
