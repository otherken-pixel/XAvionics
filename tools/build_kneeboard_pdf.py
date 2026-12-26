#!/usr/bin/env python3
"""Write a one-page kneeboard PDF for the XAVIONICS Pilot's Guide."""

from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / "docs" / "manual" / "XAVIONICS-Kneeboard-QuickRef.pdf"

LINES = [
    ("XAVIONICS KNEEBOARD QUICK REF", 16),
    ("Not for flight. Offline trainer / X-Plane 12 companion.", 9),
    ("", 10),
    ("X-PLANE 12 UDP", 12),
    ("X-Plane Settings > Network: UDP 49000, incoming connections ON.", 10),
    ("XAVIONICS Host blank = BECN discovery (239.255.1.1:49707).", 10),
    ("Same Mac: 127.0.0.1    LAN: e.g. 192.168.1.20 or 192.168.1.20:49000", 10),
    ("Allow Local Network. Same subnet. Firewall must allow UDP 49000.", 10),
    ("No multicast on iPad? Enter the X-Plane computer IP manually.", 10),
    ("", 10),
    ("GFC 500 / GMC 507", 12),
    ("AP + FD    HDG/TRK    NAV    APR    ALT    VS    IAS    VNAV    YD", 10),
    ("LVL = wings level + 0 FPM.  AP DISC disconnects. Hold 5s toggles ESP.", 10),
    ("TO on ground / GA in air.  CWS.  Pitch wheel: drag down = nose up.", 10),
    ("HDG/TRK and ALT SEL: outer coarse, inner fine, PUSH SYNC.", 10),
    ("", 10),
    ("GTN 650Xi", 12),
    ("HOME tap = Home, hold = Default Nav.  D-> tap = Direct-To, hold 2s = Smart Glide.", 10),
    ("FMS knob PUSH: PAGE -> COM STBY -> NAV STBY. Outer MHz / page, inner kHz / scroll.", 10),
    ("Hold VOL/SQ ~2s for 121.500.  OBS holds a selected course.", 10),
    ("", 10),
    ("GTX 345", 12),
    ("Modes: OFF  SBY  ON  ALT.  GND is automatic, not a key.", 10),
    ("Squawk digits 0-7 only.  VFR toggles 1200.  IDNT = 18s IDENT.", 10),
    ("CLR short = backspace.  CLR hold = cursor to digit 1.", 10),
    ("FUNC / CRSR / ENT / START / 8-up / 9-down for XPDR TMR ALT SYS menus.", 10),
    ("", 10),
    ("ATC PTT", 12),
    ("Yoke PTT or floating PTT: tap to talk, tap to send.  Mac: hold Spacebar.", 10),
    ("Read back: callsign, clearance, altitude, heading, squawk, frequency.", 10),
    ("AI ATC is optional BYOK.  Apple speech works with no key.", 10),
    ("Hybrid PTT = transcript + text reply + TTS.  Realtime Voice: Gemini, Grok, OpenAI.", 10),
    ("", 10),
    ("Help: cockpit ? button or Settings > Pilot's Guide.  Search BECN, squawk, GFC 500.", 9),
]


def pdf_escape(text: str) -> str:
    return text.replace("\\", "\\\\").replace("(", "\\(").replace(")", "\\)")


def build() -> bytes:
    y = 760
    content = ["BT", "/F1 10 Tf", "0 0 0 rg"]
    for text, size in LINES:
        content.append(f"/F1 {size} Tf")
        content.append(f"1 0 0 1 40 {y} Tm")
        content.append(f"({pdf_escape(text)}) Tj")
        y -= size + 6
    content.append("ET")
    stream = "\n".join(content).encode("latin-1", "replace")

    objects = []
    objects.append(b"<< /Type /Catalog /Pages 2 0 R >>")
    objects.append(b"<< /Type /Pages /Kids [3 0 R] /Count 1 >>")
    objects.append(
        b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] "
        b"/Contents 4 0 R /Resources << /Font << /F1 5 0 R >> >> >>"
    )
    objects.append(b"<< /Length %d >>\nstream\n" % len(stream) + stream + b"\nendstream")
    objects.append(b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>")

    out = bytearray(b"%PDF-1.4\n")
    offsets = [0]
    for i, obj in enumerate(objects, start=1):
        offsets.append(len(out))
        out.extend(f"{i} 0 obj\n".encode("ascii"))
        out.extend(obj)
        out.extend(b"\nendobj\n")
    xref = len(out)
    out.extend(f"xref\n0 {len(objects) + 1}\n".encode("ascii"))
    out.extend(b"0000000000 65535 f \n")
    for off in offsets[1:]:
        out.extend(f"{off:010d} 00000 n \n".encode("ascii"))
    out.extend(
        f"trailer\n<< /Size {len(objects) + 1} /Root 1 0 R >>\nstartxref\n{xref}\n%%EOF\n".encode(
            "ascii"
        )
    )
    return bytes(out)


def main() -> None:
    OUT.write_bytes(build())
    print(f"Wrote {OUT} ({OUT.stat().st_size} bytes)")


if __name__ == "__main__":
    main()
