STORE_ID := secure

.PHONY: run build test server-run server-build clean

run:
	flutter pub get && flutter run

build:
	flutter pub get && flutter build apk --release --target-platform android-arm64

test:
	flutter analyze && flutter test && cd server && cargo test

server-run:
	cd server && cargo run --release

server-build:
	cd server && cargo build --release

clean:
	flutter clean
	cd server && cargo clean
	rm -rf dist

include store.mk
