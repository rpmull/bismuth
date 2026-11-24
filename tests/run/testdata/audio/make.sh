#!/bin/sh
# Makes the audio decoder fixtures (sox, flac, lame, ffmpeg; kept small):
# ./make.sh makes them all (the dither makes new samples each time) and
# ./make.sh mp3 only the MP3 ones. ./make.sh check prints the hashes
# tests/run/audio_flac.out should hold, from flac -d (32-bit samples
# rounded to a float's 24 bits, as the decoder gives them).
# Each lossy file has a reference decode, as 16-bit FLAC in ref/: ffmpeg's
# for MP3 (tests/run/audio_mp3.bi compares with it) and libvorbis's
# (oggdec) for Vorbis (tests/run/audio_vorbis.bi). ./make.sh vorbis makes
# only the Vorbis ones.
set -e
cd "$(dirname "$0")"
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
if [ "$1" = "" ]; then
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

if [ "$1" = "" ] || [ "$1" = mp3 ]; then
# MP3: MPEG-1 joint stereo with short blocks (plucks) and an ID3v2 tag,
# MPEG-2 VBR, MPEG-2.5, 320 kbps with CRCs, dual channel with no LAME tag,
# and a free-format stream (no ffmpeg reference: ffmpeg cannot read one)
mkdir -p ref
sox -n -r 44100 -b 16 -c 2 "$T/pl.wav" synth 0.3 pluck 220 pluck 330 tremolo 5 30 gain -2
sox -n -r 22050 -b 16 -c 1 "$T/sw.wav" synth 0.3 sine 300-3000 gain -3
sox -n -r 8000 -b 16 -c 1 "$T/sq.wav" synth 0.3 square 200 gain -8
sox -n -r 48000 -b 16 -c 2 "$T/cl.wav" synth 0.2 square 7 square 9 gain -12
sox -n -r 32000 -b 16 -c 2 "$T/pk.wav" synth 0.2 pinknoise pinknoise gain -6
lame --silent -b 128 --add-id3v2 --tt fixture "$T/pl.wav" mp3_joint.mp3
lame --silent -V 4 "$T/sw.wav" mp3_mpeg2_vbr.mp3
lame --silent -b 16 "$T/sq.wav" mp3_mpeg25.mp3
lame --silent -b 320 -m s -p "$T/cl.wav" mp3_320_crc.mp3
lame --silent -b 96 -m d -t "$T/pk.wav" mp3_dual_notag.mp3
lame --silent --freeformat -b 200 -t "$T/pl.wav" mp3_free.mp3
# Layer II, which the decoder refuses
sox -n -r 32000 -b 16 -c 1 "$T/l2.wav" synth 0.1 sine 440
ffmpeg -v error -i "$T/l2.wav" -c:a mp2 -b:a 32k -f mp2 -y layer2.mp2
for f in mp3_joint mp3_mpeg2_vbr mp3_mpeg25 mp3_320_crc mp3_dual_notag; do
  ffmpeg -v quiet -i $f.mp3 -c:a pcm_s16le -y "$T/$f.wav"
  flac -s --no-padding -8 -f -o ref/$f.flac "$T/$f.wav"
done
fi

if [ "$1" = check ]; then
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
fi

if [ "$1" = "" ] || [ "$1" = vorbis ]; then
# Vorbis (libvorbis's oggenc): stereo plucks, low quality, mono at 22 and
# 8 kHz, 5.1 (folded to front left and right), and ffmpeg's own encoder,
# whose setup differs from libvorbis's
mkdir -p ref
sox -n -r 44100 -b 16 -c 2 "$T/pl.wav" synth 0.3 pluck 220 pluck 330 tremolo 5 30 gain -2
sox -n -r 22050 -b 16 -c 1 "$T/sw.wav" synth 0.3 sine 300-3000 gain -3
sox -n -r 8000 -b 16 -c 1 "$T/sq.wav" synth 0.3 square 200 gain -8
sox -n -r 44100 -b 16 -c 6 "$T/s6.wav" synth 0.2 sine 100 sine 200 sine 300 sine 400 sine 500 sine 600 gain -6
oggenc -Q -q 4 -o vorbis_stereo.ogg "$T/pl.wav"
oggenc -Q -q -1 -o vorbis_lowq.ogg "$T/pl.wav"
oggenc -Q -q 2 -o vorbis_mono.ogg "$T/sw.wav"
oggenc -Q -o vorbis_8k.ogg "$T/sq.wav"
oggenc -Q -o vorbis_51.ogg "$T/s6.wav"
ffmpeg -v error -i "$T/pl.wav" -c:a vorbis -strict -2 -y vorbis_ffmpeg.ogg
for f in vorbis_stereo vorbis_lowq vorbis_mono vorbis_8k vorbis_51 vorbis_ffmpeg; do
  oggdec -Q -o "$T/$f.wav" $f.ogg
  flac -s --no-padding -8 -f --channel-map=none -o ref/$f.flac "$T/$f.wav"
done
fi
