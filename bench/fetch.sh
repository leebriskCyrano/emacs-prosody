#!/usr/bin/env bash
# Fetch the "For Better For Verse" gold-standard scansion corpus (UVA).
# https://github.com/waynegraham/for_better_for_verse
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p data
if [ ! -d data/for_better_for_verse ]; then
  git clone --depth 1 https://github.com/waynegraham/for_better_for_verse \
    data/for_better_for_verse
fi
echo "poems: $(ls data/for_better_for_verse/poems/*.xml | wc -l)"
