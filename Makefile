# 常用动作的入口，等价于直接调 scripts/ 里的脚本。
#
#   make binary          编 aarch64 静态二进制（默认）
#   make ipk             出 ipk（aarch64_cortex-a53）
#   make ipk TARGET=x86_64 ARCH=x86_64
#   make publish         推到 GitHub 并建 release（要 GITHUB_TOKEN）
#
# 需要先装 rustup；交叉工具链脚本自己下。

VERSION ?= 3.6.1
TARGET  ?= aarch64
ARCH    ?= aarch64_cortex-a53
OUT     ?= agent2api_$(VERSION)_$(ARCH).ipk

.PHONY: binary ipk publish clean

binary:
	./scripts/build-musl-static.sh --target $(TARGET) --ref v$(VERSION)

ipk: binary
	python3 scripts/make_ipk.py --dist dist --arch $(ARCH) --version $(VERSION) --out $(OUT)

publish:
	./scripts/publish.sh

clean:
	rm -rf dist .build
	rm -f *.ipk
