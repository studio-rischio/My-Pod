#!/bin/bash
# Compatibility entry point for the Intel Sonoma staging command.
exec "$(dirname "$0")/fetch-sonoma-deps.sh" x86_64 "$@"
