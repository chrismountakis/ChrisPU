# ARM bare-metal toolchain for the ZedBoard firmware (Cortex-A9), so nothing has to be installed on the Mac
FROM ubuntu:22.04
RUN apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends gcc-arm-none-eabi make python3 && rm -rf /var/lib/apt/lists/*
WORKDIR /work
