LUMA ?= ../../build/luma
GTK_LIBS ?= $(shell pkg-config --libs gtk+-3.0)
BUILD ?= build

.PHONY: all run test
all: $(BUILD)/chat

$(BUILD)/chat.o: main.lm $(LUMA)
	mkdir -p "$(BUILD)"
	"$(LUMA)" build --release --obj "$<" -o "$@"

$(BUILD)/chat: $(BUILD)/chat.o
	$(CC) "$<" $(GTK_LIBS) -o "$@"

run: $(BUILD)/chat
	"$<"

test: $(BUILD)/chat
	G_DEBUG=fatal-criticals timeout 15s "$<" --self-test
