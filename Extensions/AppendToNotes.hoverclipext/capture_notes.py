#!/usr/bin/env python3
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from append_notes import run_screenshot

if __name__ == "__main__":
    raise SystemExit(run_screenshot())
