#!/usr/bin/env python3
"""Run the release script's actual post-sign policy with mocked codesign output."""
from pathlib import Path
import os
import subprocess
import tempfile

script = Path(__file__).with_name('package_release.sh').read_text()
assert script.index('STAGED_SHA=') < script.index('xcodebuild archive')
assert script.index('PRE_SIGN_SHA=') < script.index('codesign --force')
assert '--options runtime --timestamp' in script
assert script.index('Binaries/7zz"\n  codesign --force') > 0
start = script.index('BUNDLED_SHA=')
end = script.index('BUNDLED_MODE=', start)
policy = script[start:end]
with tempfile.TemporaryDirectory() as directory:
    root = Path(directory)
    mock = root / 'codesign'
    mock.write_text('''#!/bin/bash
if [[ "$1" == "--verify" ]]; then exit "${MOCK_VALID}"; fi
if [[ "${@: -1}" == "app" ]]; then
  echo "TeamIdentifier=TEAM" >&2
else
  echo "TeamIdentifier=${MOCK_TEAM}" >&2
  echo "flags=${MOCK_FLAGS}" >&2
fi
''')
    mock.chmod(0o755)
    binary = root / '7zz'
    binary.write_bytes(b'upstream')
    import hashlib
    digest = hashlib.sha256(binary.read_bytes()).hexdigest()
    cases = [
        ('adhoc pinned', True, digest, 0, 'TEAM', '0x10000(runtime)', True),
        ('adhoc modified', True, 'wrong', 0, 'TEAM', '0x10000(runtime)', False),
        ('developer resigned', False, 'old digest', 0, 'TEAM', '0x10000(runtime)', True),
        ('developer invalid', False, digest, 1, 'TEAM', '0x10000(runtime)', False),
        ('developer wrong team', False, digest, 0, 'OTHER', '0x10000(runtime)', False),
        ('developer no runtime', False, digest, 0, 'TEAM', '0x0', False),
    ]
    for name, adhoc, pinned, valid, team, flags, expected in cases:
        env = dict(os.environ, PATH=f'{root}:/usr/bin:/bin', SKIP_SIGN=str(adhoc).lower(),
                   BUNDLED_7ZZ=str(binary), PINNED_7ZZ_SHA256=pinned, APP_PATH='app', TEAM_ID='TEAM',
                   MOCK_VALID=str(valid), MOCK_TEAM=team, MOCK_FLAGS=flags)
        result = subprocess.run(['bash', '-euo', 'pipefail', '-c', policy], env=env, capture_output=True)
        assert (result.returncode == 0) == expected, (name, result.stdout, result.stderr)
        print(f'PASS: {name}')
print('6 release policy cases passed; no real signing or upload performed')
