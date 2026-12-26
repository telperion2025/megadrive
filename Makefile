FPC ?= fpc
FPCFLAGS ?= -O2 -Mobjfpc -Sh
SRC := src
BUILD := build
PASCAL = mkdir -p $(BUILD)/units/$(notdir $@) && $(FPC) $(FPCFLAGS) -Fu$(SRC) -FU$(BUILD)/units/$(notdir $@) -FE$(BUILD)/units/$(notdir $@) $< && mv -f $(BUILD)/units/$(notdir $@)/$(notdir $@) $@

.PHONY: all check smoke smoke-sdl smoke-window clean
all: $(BUILD)/megadrive $(BUILD)/runtests $(BUILD)/mkbootrom

$(BUILD):
	mkdir -p $(BUILD)

$(BUILD)/cpuexc: tests/cpuexc.pas $(SRC)/m68k.pas $(SRC)/cycles68k.inc $(SRC)/savestate.pas | $(BUILD)
	$(PASCAL)

$(BUILD)/cpuvec: tests/cpuvec.pas $(SRC)/m68k.pas $(SRC)/cycles68k.inc $(SRC)/savestate.pas | $(BUILD)
	$(PASCAL)

$(BUILD)/cputiming: tests/cputiming.pas $(SRC)/m68k.pas $(SRC)/cycles68k.inc $(SRC)/savestate.pas | $(BUILD)
	$(PASCAL)

$(BUILD)/megadrive: megadrive.lpr $(wildcard $(SRC)/*.pas) | $(BUILD)
	$(PASCAL)

$(BUILD)/runtests: tests/runtests.pas tests/bootrom.pas $(wildcard $(SRC)/*.pas) | $(BUILD)
	$(PASCAL)

$(BUILD)/mkbootrom: tests/mkbootrom.pas tests/bootrom.pas | $(BUILD)
	$(PASCAL)

check: all $(BUILD)/cpuexc $(BUILD)/cputiming
	$(BUILD)/cpuexc
	$(BUILD)/cputiming
	$(BUILD)/runtests
	$(MAKE) smoke

smoke: all
	$(BUILD)/mkbootrom $(BUILD)/smoke.bin
	$(BUILD)/megadrive --headless --frames 2 --no-sram --ppm $(BUILD)/smoke.ppm --wav $(BUILD)/smoke.wav --save-state $(BUILD)/smoke.mdstate $(BUILD)/smoke.bin
	$(BUILD)/megadrive --headless --frames 1 --no-sram --load-state $(BUILD)/smoke.mdstate $(BUILD)/smoke.bin
	test -s $(BUILD)/smoke.ppm
	test -s $(BUILD)/smoke.wav
	test -s $(BUILD)/smoke.mdstate

smoke-sdl: all
	$(BUILD)/mkbootrom $(BUILD)/smoke.bin
	SDL_VIDEODRIVER=dummy SDL_AUDIODRIVER=dummy $(BUILD)/megadrive --window --frames 2 --scale 1 --no-sram --wav $(BUILD)/smoke-sdl.wav $(BUILD)/smoke.bin
	SDL_VIDEODRIVER=dummy SDL_AUDIODRIVER=invalid $(BUILD)/megadrive --window --frames 1 --scale 1 --no-audio --no-sram $(BUILD)/smoke.bin
	test -s $(BUILD)/smoke-sdl.wav

# A real window through a virtual X server; the dummy driver skips the graphics driver.
smoke-window: all
	$(BUILD)/mkbootrom $(BUILD)/smoke.bin
	SDL_AUDIODRIVER=dummy xvfb-run -a $(BUILD)/megadrive --window --frames 30 --no-sram $(BUILD)/smoke.bin

clean:
	rm -rf $(BUILD)
