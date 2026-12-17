ODIN ?= odin
CC ?= clang
UNAME_S := $(shell uname -s)
UNAME_M := $(shell uname -m)

ifeq ($(UNAME_S),Darwin)
  TARGET := macos-$(UNAME_M)
else
  TARGET := linux-$(UNAME_M)
endif

BUILD_DIR := build/$(TARGET)

.PHONY: all test build-lib build-cli test-c-abi test-macos-au smoke-render clean

all: test build-lib build-cli test-c-abi

test:
	python3 -m unittest discover -s tests/packaging
	$(ODIN) test tests/dsp -collection:sfft=packages
	$(ODIN) test tests/engine -collection:sfft=packages

build-lib:
	./scripts/build-engine.sh --lib-only

build-cli:
	./scripts/build-engine.sh --cli-only

test-c-abi: build-lib
	$(CC) -std=c11 -Wall -Wextra -Werror -Iinclude tests/interop/c_abi_test.c $(BUILD_DIR)/libsamplerfft.a -lm -lpthread -o $(BUILD_DIR)/c_abi_test
	./$(BUILD_DIR)/c_abi_test

test-macos-au: build-lib
	$(CC) -fobjc-arc -Wall -Wextra -Iinclude -Imacos/AudioUnit tests/interop/audio_unit_test.m macos/AudioUnit/SFFTAudioUnit.m macos/AudioUnit/SFFTAudioFileLoader.m $(BUILD_DIR)/libsamplerfft.a -framework Foundation -framework AudioToolbox -framework AVFoundation -o $(BUILD_DIR)/audio_unit_test
	./$(BUILD_DIR)/audio_unit_test

smoke-render: build-cli
	python3 -c 'import math, struct, wave; w=wave.open("/tmp/sfft_smoke_in.wav","w"); w.setnchannels(1); w.setsampwidth(2); w.setframerate(44100); w.writeframes(b"".join(struct.pack("<h", int(16000*math.sin(2*math.pi*440*i/44100))) for i in range(44100))); w.close()'
	./$(BUILD_DIR)/samplerfft-render --in /tmp/sfft_smoke_in.wav --out /tmp/sfft_smoke_out.wav --stretch 4 --fft 4096 --duration 4 --seed 42
	python3 -c 'import struct; b=open("/tmp/sfft_smoke_out.wav","rb").read(); assert b[:4]==b"RIFF" and b[8:12]==b"WAVE"; fmt_tag,ch,sr=struct.unpack("<HHI", b[20:28]); data_sz=struct.unpack("<I", b[40:44])[0]; assert fmt_tag==3 and sr==44100 and data_sz >= 44100*3*4; print("Smoke render OK:", data_sz//4, "frames (f32)")'
	rm -f /tmp/sfft_smoke_in.wav /tmp/sfft_smoke_out.wav

clean:
	rm -rf build macos/SamplerFFT.xcodeproj
