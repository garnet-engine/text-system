# Builds the Core Text bridge on macOS. Other platforms have nothing to build:
# Garnet::Text.system_family falls back to a system font file with HarfBuzz.
# iOS builds compile system_font.c beside the app host instead.
ifeq ($(shell uname -s),Darwin)
all: libgarnet_text_system.a
system_font.o: system_font.c
	xcrun clang -O2 -Wall -Wextra -c $< -o $@
libgarnet_text_system.a: system_font.o
	ar rcs $@ $<
else
all:
endif
clean:
	rm -f system_font.o libgarnet_text_system.a
.PHONY: all clean
