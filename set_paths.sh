#!/bin/bash
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export PROJECT_DIR="$SCRIPT_DIR"
export SNORT_BIN="$PROJECT_DIR/snort-install/bin/snort"
export CONFIG_DIR="$PROJECT_DIR/config"
export ML_DIR="$PROJECT_DIR/ml-models"
export LD_LIBRARY_PATH="$PROJECT_DIR/snort-install/lib:$LD_LIBRARY_PATH"
export PATH="$PROJECT_DIR/snort-install/bin:$PATH"
