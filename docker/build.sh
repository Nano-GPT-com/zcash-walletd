#!/bin/bash

# Call this script from root directory!

docker build --platform linux/amd64 -t ghcr.io/nano-gpt-com/zcash-walletd:latest -f docker/Dockerfile .
