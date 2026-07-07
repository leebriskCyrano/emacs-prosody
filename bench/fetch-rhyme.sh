#!/usr/bin/env bash
# Fetch the Chicago Rhyming Poetry Corpus gold data (Reddy & Sonderegger).
# https://github.com/sravanareddy/rhymedata
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p data/rhymedata
if [ ! -f data/rhymedata/all.pgold ]; then
  curl -sL -o data/rhymedata/all.pgold \
    https://raw.githubusercontent.com/sravanareddy/rhymedata/master/english_gold/all.pgold
fi
echo "stanzas: $(grep -c '^POEM' data/rhymedata/all.pgold)"
