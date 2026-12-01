#!/usr/bin/env bash

DEST="services"
mkdir -p "$DEST"

for repo in \
  https://github.com/Roman-cpp/nexus-service-frontend.git \
  https://github.com/Roman-cpp/nexus-service.git \
  https://github.com/Roman-cpp/auth-service.git \
  https://github.com/Roman-cpp/voice-rooms-service.git
do
  name=$(basename "$repo" .git)
  git clone "$repo" "$DEST/$name"
done