#!/bin/zsh
# Starts one llama-server for this folder's model.
#
# Orchestrator runs it as:
#   start-server.sh -c <window x slots> -np <slots> --port <port> [--reasoning-effort <level>]
# Two rules:
#   1. exec the server, so the process Orchestrator started is the server.
#   2. pass "$@" last: llama-server takes the last value of a repeated flag,
#      so Orchestrator's -c, -np and --port win over the defaults below.
#
# By hand:  ./start-server.sh -c 131072 -np 1
cd "$(dirname "$0")"

SERVER=llama.cpp/llama-b13019/llama-server          # EDIT: the server binary
MODEL=models/my-model/my-model.gguf                 # EDIT: the model file

# EDIT: the flags the model needs. These are the ones tested with
# Qwen4-35B-A3B on an M4 Max (see tested-models.md): all layers on the GPU,
# the model's own chat template, memory-mapped loading, built-in drafting,
# and the sampling values its authors recommend.
exec "$SERVER" \
  -m "$MODEL" \
  -ngl 99 --jinja \
  --load-mode mmap --lazy-mode on -ot per_layer_token_embd=CPU \
  --spec-type draft-mtp --spec-draft-n-max 2 \
  --temp 1.0 --top-p 0.95 --top-k 20 --min-p 0.0 \
  --host 127.0.0.1 --port 8088 -c 32768 \
  "$@"
