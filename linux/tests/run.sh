#!/bin/bash
# Tests CSS on Linux without a Pi or speakers. Needs Docker.
set -e
cd "$(dirname "$0")/../.."
docker build --quiet --file linux/tests/Dockerfile --tag css-test . >/dev/null
shared=$(docker volume create)
kitchen=$(docker run --detach --rm --volume "$PWD:/css:ro" --volume "$shared:/shared" css-test /css/linux/tests/kitchen.sh)
trap 'docker stop --time 1 "$kitchen" >/dev/null; docker volume rm "$shared" >/dev/null' EXIT
run() { docker run --rm --volume "$PWD:/css:ro" --volume "$shared:/shared" --workdir /css/linux css-test "$@"; }
run /venv/bin/python tests/engine_test.py
run bash -c 'mkdir -p /run/dbus && dbus-daemon --system --fork && /venv/bin/python tests/bluetooth_test.py'
run tests/simulate.sh /venv/bin/python tests/end_to_end.py
