#!/bin/bash
# setup.sh DIR: packs DIR's src and build and installs it into Blender's resources DIR/res
cd "$(dirname "$0")/$1" || exit 1
rm -rf res flex.zip; mkdir -p res
python3 -m zipfile -c flex.zip src/__init__.py src/blender_manifest.toml src/hosek_wilkie.npy src/hosek_wilkie.LICENSE build/renderer build/renderer-vulkan build/native $(ls build/bluenoise-512x512x32.bin 2>/dev/null)
BLENDER_USER_RESOURCES=$PWD/res blender -b --command extension install-file -r user_default -e flex.zip && rm flex.zip
