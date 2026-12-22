"""Writes a one-minute, two-track MIDI file for looking at the preview: make-midi.py out.mid"""
import struct
import sys

TICKS = 480  # per beat, at the default 120 bpm


def varlen(n):
    out = [n & 0x7F]
    while n := n >> 7:
        out.insert(0, n & 0x7F | 0x80)
    return bytes(out)


def track(name, channel, notes, beats, length):
    data = b"\x00\xff\x03" + varlen(len(name)) + name.encode()
    for i in range(int(120 / beats)):
        pitch = notes[i % len(notes)]
        data += b"\x00" + bytes([0x90 | channel, pitch, 90])
        data += varlen(int(TICKS * length)) + bytes([0x80 | channel, pitch, 0])
        data += varlen(int(TICKS * (beats - length))) + bytes([0xB0 | channel, 7, 100])
    data += b"\x00\xff\x2f\x00"
    return b"MTrk" + struct.pack(">I", len(data)) + data


with open(sys.argv[1], "wb") as f:
    f.write(b"MThd" + struct.pack(">IHHH", 6, 1, 2, TICKS))
    f.write(track("acoustic_piano", 0, [60, 64, 67, 72, 76, 72, 67, 64], 0.5, 0.4))
    f.write(track("acoustic_bass", 1, [36, 43, 41, 43], 2, 1.75))
