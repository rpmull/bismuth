#!/bin/sh
# Makes the audio decoder fixtures (sox, flac; kept small): ./make.sh
# makes them (the dither makes new samples each time), ./make.sh check
# prints the hashes tests/run/audio_flac.out should hold, from flac -d
# (32-bit samples rounded to a float's 24 bits, as the decoder gives them).
set -e
cd "$(dirname "$0")"
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
if [ "$1" != check ]; then
# a chord with a sweep and a little noise, so every predictor gets used
sox -n -r 44100 -b 16 -c 2 "$T/st16.wav" synth 0.3 sine 220-880 sine 330 tremolo 6 40 gain -3 dither
flac -s --no-padding -8 -f -o flac_s16_44k.flac "$T/st16.wav"
flac -s --no-padding -0 -f -o flac_s16_fixed.flac "$T/st16.wav"
sox -n -r 48000 -b 24 -c 1 "$T/m24.wav" synth 0.25 pluck 440 gain -1 dither
flac -s --no-padding -5 -f -o flac_s24_mono.flac "$T/m24.wav"
sox -n -r 8000 -b 8 -c 1 "$T/m8.wav" synth 0.3 square 300 gain -6
flac -s --no-padding -5 -f -o flac_u8_8k.flac "$T/m8.wav"
sox -n -r 22050 -b 16 -c 6 "$T/s51.wav" synth 0.15 sine 100 sine 200 sine 300 sine 400 sine 500 sine 600 gain -6
flac -s --no-padding -5 -f -o flac_51.flac "$T/s51.wav"
# 16-bit audio in a 24-bit stream: wasted bits
sox "$T/st16.wav" -b 24 "$T/w24.wav"
flac -s --no-padding -5 -f -o flac_wasted.flac "$T/w24.wav"
sox -n -r 96000 -b 32 -c 2 "$T/s32.wav" synth 0.05 sine 1000 sine 1500 gain -1
flac -s --no-padding -5 -f -o flac_s32.flac "$T/s32.wav"
# white noise: escaped (verbatim) partitions and subframes
sox -n -r 32000 -b 16 -c 1 "$T/n.wav" synth 0.1 whitenoise
flac -s --no-padding -5 -f -o flac_noise.flac "$T/n.wav"
# small blocks with an odd sample rate, mid/side forced
sox "$T/st16.wav" -r 37800 "$T/odd.wav"
flac -s --no-padding -5 -b 1152 -M -f -o flac_odd.flac "$T/odd.wav"
fi

  for f in flac_*.flac; do
    flac -s -d -c --force-raw-format --endian=little --sign=signed "$f" > "$T/raw"
    bits=$(metaflac --show-bps "$f"); ch=$(metaflac --show-channels "$f")
    python3 -c '
import sys, struct
raw = open(sys.argv[1], "rb").read(); bits = int(sys.argv[2]); ch = int(sys.argv[3])
w = (bits + 7) // 8
n = len(raw) // w
h = 14695981039346656037
for i in range(n):
    if i % ch >= 2: continue
    v = int.from_bytes(raw[i*w:(i+1)*w], "little", signed=True)
    if bits > 24: v = int(struct.unpack("f", struct.pack("f", v))[0])   # as a float holds it
    h = ((h ^ (v & 0xffffffff)) * 1099511628211) & 0xffffffffffffffff
print(sys.argv[4], "%x" % h)' "$T/raw" "$bits" "$ch" "$f"
  done
