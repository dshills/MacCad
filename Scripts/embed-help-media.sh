#!/bin/bash
# Bundle the local illustrations with the app. Reuse unchanged files on incremental builds.
set -euo pipefail
cd "$(dirname "$0")/.."
dest="${1:?Expected the HelpMedia destination directory}"
mkdir -p "$dest"
for source in \
    docs/assets/{maccad-imperial,218-aurelia}.gif \
    docs/screenshots/{workspace-monarch,workspace-compact-search,workspace-pick-face,workspace-shop,direct-preview,saros-smart-joint,cyclone-blueprint-section,cyclone-exploded,cyclone-engineering,spindle-cartridge-drawing,planetary-mass,live-link-review,janus-repair,kraz-linked-dimensions,steel-flange}.png \
    docs/screenshots/driving-sketch.jpg \
    Examples/screenshots/{01-first-plate,04-rounded-aluminum-enclosure,05-hollow-tube-elbow,08-split-transition-duct,10-metric-thread-pair,247-simulation,269-freeform,270-study,273-displacement,275-nautilus,275-propeller,275-planetary,276-leonardo,278-portofino,279-seabird,280-levante,281-brezza,303-orbita,383-galileo-mount,384-fabrica,385-bronica-field-kit,386-veloce}.png \
    Examples/screenshots/{01-copy-four,12-drafted-housing,16-spindle-cartridge,18-meridian-raised,150-arcturus,168-kitalpha-blue,183-kochab,190-marfik-lift,201-monarch-stepped-shaft,213-denebola-spoked-drive,217-capella-cinema,221-grus-flat,239-pyxis-enclosure,253-lira,258-bellini,273-maranello,285-locating-lip,294-galvani}.webp
do
    target="$dest/${source##*/}"
    if [[ ! -f "$target" || "$source" -nt "$target" || "$0" -nt "$target" ]]; then
        case "$source" in
            *.png|*.jpg) /usr/bin/sips -Z 950 "$source" --out "$target" >/dev/null ;;
            *) cp "$source" "$target" ;;
        esac
    fi
done

# Offline scripts are inert until the user explicitly previews them.
studio="$(dirname "$dest")/ScriptStudio"
mkdir -p "$studio"
for source in Scripts/maccad.py Scripts/maccad_mcp.py Examples/scripts/384-fabrica.py; do
    target="$studio/${source##*/}"
    if ! cmp -s "$source" "$target"; then cp "$source" "$target"; fi
done
