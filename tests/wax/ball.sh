#!/bin/bash
# ball.sh DIR [NAME=VALUE...]...: one render per argument, each in a Blender of its own
H="$(cd "$(dirname "$0")" && pwd)"; D=$1; shift
export BLENDER_USER_RESOURCES=$H/$D/res OPTIX_CACHE_PATH=$H/$D/cache; mkdir -p $H/$D/cache $H/$D/out
echo "tree $D, renderer $(sha256sum < $H/$D/build/renderer | cut -c1-16)"
for set; do echo "== $set"; env OUT=$H/$D/out/$(echo $set | tr ' =/' '__-') $set timeout -k 5 ${LIMIT:-100} blender -b --factory-startup --python-exit-code 1 --addons bl_ext.user_default.flex_cuda_pt -P $H/ball.py 2>&1 | grep -vE '^(Fra:|Saved|$)|^SET|Time:' | tail -${TAIL:-25}; done
