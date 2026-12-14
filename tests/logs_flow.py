"""Run after installing the three CLIs on PATH. No real user logs or project needed."""
import datetime
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time


def invoke(tool, *args, code=0, env=None):
    result = subprocess.run([shutil.which(tool), *args], cwd=project, env=env or isolated,
                            capture_output=True, timeout=15)
    assert result.returncode == code, (tool, args, result.returncode, result.stderr[:1000])
    return result


def check(tool, command, code):
    folder = base / tool / 'logs'
    assert b'No failure logs' in invoke(tool, 'logs', '--last').stdout
    assert b'logs' in invoke(tool, '--help').stdout
    assert not folder.exists()
    failure = invoke(tool, command, code=code)
    first, = folder.glob('*.log')
    assert str(first).encode() in failure.stderr
    assert invoke(tool, 'logs', '--last').stdout == first.read_bytes()
    record = json.loads(first.read_bytes())
    assert record['tool'] == tool and record['exit_code'] == code and record['elapsed_ms'] >= 0
    assert record['command'] == f'{tool} {command}' and record['cwd'] == str(project)
    assert record['version'] in invoke(tool, '--version').stdout.decode()
    assert record['stage'] and record['error_type'] and record['os'] and record['arch']
    datetime.datetime.fromisoformat(record['timestamp'].replace('Z', '+00:00'))
    if tool == 'zig-release':
        assert record['child']['program'] == 'git' and record['child']['exit_code'] != 0
    invoke(tool, '--password=never-record-this', code=2)
    assert b'never-record-this' not in invoke(tool, 'logs', '--last').stdout
    assert len(invoke(tool, 'logs').stdout.splitlines()) == 2
    invoke(tool, 'logs', '--clean', '--last', code=2)
    assert first.exists()
    other = folder / 'user.log'
    other.write_text('keep')
    old = time.time() - 31 * 86400
    os.utime(first, (old, old))
    assert len(invoke(tool, 'logs').stdout.splitlines()) == 1 and not first.exists()
    for i in range(20):
        invoke(tool, f'--bad-argument-{i}', code=2)
    entries = list(folder.glob('failure-*.log'))
    assert len(entries) == 20 and all(p.stat().st_size <= 5 * 1024 * 1024 for p in entries)
    newest = Path(invoke(tool, 'logs').stdout.decode().splitlines()[0])
    assert invoke(tool, 'logs', '--last').stdout == newest.read_bytes()
    newest.write_bytes(b'x' * (5 * 1024 * 1024 + 1))
    assert b'InvalidLogFile' in invoke(tool, 'logs', '--last', code=1).stderr
    invoke(tool, 'logs', '--clean')
    assert list(folder.iterdir()) == [other] and other.read_text() == 'keep'
    bad = dict(isolated, LOCALAPPDATA=str(other), XDG_STATE_HOME=str(other), HOME=str(other))
    failed = invoke(tool, command, code=code, env=bad)
    assert b'Cannot save diagnostic log' in failed.stderr
    assert failure.stderr.split(b'Detailed log:')[0] in failed.stderr
    assert not list(project.iterdir())


with tempfile.TemporaryDirectory(prefix='cli-logs-') as tmp:
    project = Path(tmp).resolve() / 'project'
    project.mkdir()
    data = project.parent / 'user data'
    base = data / 'Library/Logs' if sys.platform == 'darwin' else data
    isolated = dict(os.environ, LOCALAPPDATA=str(data), XDG_STATE_HOME=str(data), HOME=str(data),
                    DIAGNOSTIC_SECRET='never-record-this', GIT_CEILING_DIRECTORIES=str(project.parent))
    for case in [('zig-wiki', 'check', 2), ('zig-publish', 'build', 3), ('zig-release', 'plan', 1)]:
        check(*case)
    invoke('zig-wiki', 'init')
    invoke('zig-wiki', 'check')
    assert not list((base / 'zig-wiki/logs').glob('failure-*.log'))
    (project / 'wiki/index.md').write_text('[broken](missing-file.md)\n')
    result = invoke('zig-wiki', 'report', '--format', 'json', code=1)
    assert json.loads(result.stdout)['blocking'] and b'Detailed log:' in result.stderr
    assert json.loads(invoke('zig-wiki', 'logs', '--last').stdout)['stage'] == 'broken_links'
    (project / 'zig-publish.json').write_text(json.dumps({
        'build': [{'program': 'python', 'args': ['-c',
            'import sys;sys.stderr.write("permission denied: never-record-this\\n" + "x"*100000);sys.exit(37)']}],
        'artifacts': [{'source': 'zig-out/test.txt', 'destination': 'test.txt'}],
    }))
    result = invoke('zig-publish', 'build', code=6)
    assert b'x' * 100000 in result.stderr
    raw = invoke('zig-publish', 'logs', '--last').stdout
    assert b'never-record-this' not in raw
    record = json.loads(raw)
    assert record['stage'] == 'build' and record['child']['exit_code'] == 37
    assert record['child']['command_index'] == 1 and record['child']['stderr'] == ''
    # A background process can keep the caller's stderr open after its parent exits.
    # Redirect it to a regular file so this test waits for the CLI, not for pipe EOF.
    stop = project / 'stop'
    background = (
        'from pathlib import Path; import os, sys, time\n'
        'for _ in range(200):\n'
        '    if Path(sys.argv[1]).exists(): break\n'
        '    time.sleep(0.05)\n'
        'os.close(2); Path(sys.argv[1] + ".done").touch()\n'
    )
    command = (
        'import os, stat, subprocess, sys\n'
        'if not stat.S_ISREG(os.fstat(sys.stderr.fileno()).st_mode): sys.exit(38)\n'
        'subprocess.Popen([sys.executable, "-c", sys.argv[1], sys.argv[2]], '
        'stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, cwd=os.path.dirname(sys.executable))\n'
        'sys.stderr.write("build stderr\\n"); sys.exit(37)\n'
    )
    (project / 'zig-publish.json').write_text(json.dumps({
        'build': [{'program': 'python', 'args': ['-c', command, background, str(stop)]}],
        'artifacts': [{'source': 'zig-out/test.txt', 'destination': 'test.txt'}],
    }))
    output = Path(tmp) / 'build-stderr.txt'
    try:
        with output.open('wb') as stderr:
            result = subprocess.run([shutil.which('zig-publish'), 'build'], cwd=project,
                                    env=isolated, stdout=subprocess.DEVNULL, stderr=stderr, timeout=5)
        assert result.returncode == 6 and b'build stderr' in output.read_bytes()
        child = json.loads(invoke('zig-publish', 'logs', '--last').stdout)['child']
        assert child['exit_code'] == 37 and child['command_index'] == 1
    finally:
        stop.touch()
    done = stop.with_suffix('.done')
    deadline = time.monotonic() + 5
    while not done.exists() and time.monotonic() < deadline:
        time.sleep(0.05)
    assert done.exists(), 'background fixture did not release stderr'
    invoke('zig-publish', 'logs', '--clean')
    assert json.loads(invoke('zig-wiki', 'logs', '--last').stdout)['exit_code'] == 1
    print('Three-tool failure logs: isolation, retention, redaction, stream forwarding and exit codes passed.')
