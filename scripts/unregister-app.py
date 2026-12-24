#!/usr/bin/env python3
"""Drop one app copy a release script made from LaunchServices, without deleting anything.

Usage: python3 -I scripts/unregister-app.py PATH/Dilated.app

Never fails the caller: any problem is one warning line on stderr.
"""
import os
import subprocess
import sys

LSREGISTER = ('/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework'
              '/Support/lsregister')
TIMEOUT = 10


def unregister_app(app):
    """Run `lsregister -u` for exactly this app. Call it while the app still exists on disk."""
    try:
        path = os.path.abspath(app)
        # A symlink could stand for a copy the caller didn't make.
        if os.path.islink(path) or not os.path.isdir(path):
            return
        path = os.path.realpath(path)
        if not path.endswith('.app') or path.startswith('/Applications/'):
            return
        result = subprocess.run([LSREGISTER, '-u', path], capture_output=True, timeout=TIMEOUT)
        if result.returncode:
            print(f'warning: lsregister -u exited {result.returncode} for {path}', file=sys.stderr)
    except (OSError, subprocess.SubprocessError) as error:
        reason = ' '.join(str(error).split())
        print(f'warning: could not unregister {app} from LaunchServices: {reason}', file=sys.stderr)


if __name__ == '__main__':
    for argument in sys.argv[1:]:
        unregister_app(argument)
