"""Exercise the three built CLIs in disposable Git repositories (Python stdlib)."""
import json
import os
import shutil
from pathlib import Path
import subprocess
import sys
import tempfile


PLAN = '.zig-release/plan.json'
TRAILERS = {
    'Change-Class': 'internal', 'Docs-Impact': 'none', 'Release-Note': 'yes',
    'Affected': 'build.zig', 'Verification': 'zig build',
}
PAGE = '''---
id: release.fixture
kind: contract
status: active
owner: release
updated: 2026-12-14
code_refs:
  - build.zig
  - build.zig.zon
  - zig-publish.json
contract_refs: []
supersedes: []
---
# Release fixture
'''


def run(root, *args, rc=0, contains=None, stdin=None):
    result = subprocess.run(args, cwd=root, capture_output=True, text=True,
                            encoding='utf-8', errors='replace', input=stdin, timeout=30)
    assert result.returncode == rc, (args, result.returncode, result.stdout, result.stderr)
    if contains:
        assert contains in result.stdout + result.stderr, (args, result.stdout, result.stderr)
    return result.stdout


def put(root, name, content):
    path = root / name
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(content, encoding='utf-8', newline='\n')


def commit(root, subject, trailers=TRAILERS):
    body = 'why: exercise the release handoff\nwhat: stage the application asset\ncontract: none'
    block = '\n'.join(f'{key}: {value}' for key, value in trailers.items())
    run(root, 'git', 'add', '--all')
    run(root, 'git', 'commit', '-m', subject, '-m', body, '-m', block)
    return run(root, 'git', 'rev-parse', 'HEAD').strip()


def fixture(root, trailers=TRAILERS):
    root.mkdir()
    run(root, 'git', 'init', '-b', 'main')
    run(root, 'git', 'config', 'user.email', 'release@example.invalid')
    run(root, 'git', 'config', 'user.name', 'Release fixture')
    run(root, 'git', 'config', 'commit.gpgsign', 'false')
    run(root, 'git', 'config', 'tag.gpgsign', 'false')
    put(root, '.gitignore', '.zig-release/\n.zig-cache/\nzig-out/\ndist/\n')
    put(root, 'build.zig.zon', '.{ .name = .fixture, .version = "0.0.0", .fingerprint = 0x05e540ee54771320, .paths = .{""} }\n')
    put(root, 'build.zig', 'const std = @import("std");\n'
        'pub fn build(b: *std.Build) void {\n'
        '    b.installFile("source.txt", "app.txt");\n}\n')
    put(root, 'source.txt', 'release artifact\n')
    put(root, 'zig-publish.json', json.dumps({
        'build': [{'program': 'zig', 'args': ['build', 'install']}],
        'artifacts': [{'source': 'zig-out/app.txt', 'destination': 'app.txt'}],
    }))
    put(root, 'wiki/index.md', '# Wiki\n\n- [Contract](active/release.md)\n')
    put(root, 'wiki/active/release.md', PAGE)
    return commit(root, 'feat(release): install the fixture', trailers)


def plan(root, path=PLAN):
    run(root, 'zig-release', 'plan', '--output', path)
    return json.loads((root / path).read_text(encoding='utf-8'))


def report(root, path=PLAN, rc=0, **opts):
    return json.loads(run(root, 'zig-wiki', 'report', '--release-plan', path,
                          '--format', 'json', rc=rc, **opts))


def finalize(root, path=PLAN, confirm=True, **opts):
    args = ['zig-release', 'finalize', '--plan', path]
    if confirm:
        args.append('--yes')
    return run(root, *args, **opts)


def release_state(root):
    return (run(root, 'git', 'rev-parse', 'HEAD'), run(root, 'git', 'tag', '--list'),
            (root / 'build.zig.zon').read_bytes(),
            (root / 'CHANGELOG.md').read_bytes() if (root / 'CHANGELOG.md').exists() else None)


def adoption(root):
    first = fixture(root, {})
    before_init = release_state(root)
    run(root, 'zig-release', 'init', '--dry-run')
    assert not (root / 'zig-release.json').exists()
    run(root, 'zig-release', 'init')
    assert json.loads((root / 'zig-release.json').read_bytes())['reviewedOnly'] is False
    assert release_state(root) == before_init
    (root / 'zig-release.json').unlink()
    original = plan(root)
    assert original['base_ref'] is None and not original['commits'][0]['complete']
    run(root, 'git', 'commit', '--allow-empty', '-m', 'fix(release): old adjustment')
    base = run(root, 'git', 'rev-parse', 'HEAD').strip()
    config = 'zig-release.json'
    put(root, config, json.dumps({'initialBase': base}))
    run(root, 'zig-release', 'patch', stdin='n\n', contains='install the fixture')

    # A non-release tag must not suppress adoption, nor may its own SHA stand for a commit.
    run(root, 'git', 'tag', '-a', 'archive', '-m', 'old snapshot')
    marker = run(root, 'git', 'rev-parse', 'archive').strip()
    tree = run(root, 'git', 'rev-parse', 'HEAD^{tree}').strip()
    unrelated = run(root, 'git', 'commit-tree', tree, '-m', 'other history').strip()
    path = '.zig-release/adoption.json'
    for bad in (None, 1, '', 'HEAD', base[:12], base.upper(), 'g' * len(base)):
        put(root, config, json.dumps({'initialBase': bad}))
        run(root, 'zig-release', 'plan', '--output', path, rc=1, contains='InvalidConfig')
        assert not (root / path).exists()
    for bad in ('0' * 40, '0' * 64, marker, tree, unrelated):
        put(root, config, json.dumps({'initialBase': bad}))
        run(root, 'zig-release', 'plan', '--output', path, rc=1, contains='InvalidInitialBase')
        assert not (root / path).exists()
    put(root, config, json.dumps({'reviewedOnly': 'true'}))
    run(root, 'zig-release', 'plan', '--output', path, rc=1, contains='InvalidConfig')

    put(root, config, json.dumps({'initialBase': base, 'reviewedOnly': True}))
    saved_config = (root / config).read_bytes()
    run(root, 'zig-release', 'init')
    assert (root / config).read_bytes() == saved_config
    put(root, 'wiki/active/release.md', PAGE.replace('contract_refs: []', 'contract_refs: [zig-release.json]'))
    put(root, 'build.zig', (root / 'build.zig').read_text() + '// reviewed change\n')
    code = commit(root, 'feat(release): start reviewed releases')
    before = release_state(root)
    run(root, 'zig-release', stdin='y\n', contains='usage:')
    assert release_state(root) == before
    for args in (['patch'], ['2.4.0']):
        run(root, 'zig-release', *args, stdin='y\n', rc=1, contains='ReviewedOnly')
    for bad in ('0.0.0', 'v2.4.0', '02.4.0'):
        run(root, 'zig-release', 'plan', '--output', path, '--bump', bad, rc=1)
    run(root, 'zig-release', 'plan', '--output', path, '--bump', '2.4.0',
        contains=f'Warning: initialBase {base} excludes')
    proposal = json.loads((root / path).read_bytes())
    assert proposal.keys() == original.keys() and proposal['schema'] == original['schema']
    assert proposal['base_ref'] == base and proposal['code_head'] == code
    assert proposal['proposed_tag'] == 'v2.4.0'
    assert proposal['changed_paths'] == ['build.zig', 'wiki/active/release.md', config]
    assert [entry['hash'] for entry in proposal['commits']] == [code]
    assert 'old adjustment' not in proposal['changelog_preview']
    assert 'start reviewed releases' in proposal['changelog_preview']
    assert not report(root, path)['blocking']

    # Recompute from the selected config, not the saved base_ref. An earlier boundary
    # also exposes the incomplete adjustment, which cannot be waived by a later commit.
    older = '.zig-release/older.json'
    put(root, older, json.dumps({'initialBase': first, 'reviewedOnly': True}))
    run(root, 'zig-release', 'finalize', '--config', older, '--plan', path, '--yes',
        rc=1, contains='PlanChanged')
    wider = '.zig-release/wider.json'
    run(root, 'zig-release', 'plan', '--config', older, '--output', wider)
    run(root, 'zig-release', 'finalize', '--config', older, '--plan', wider, '--yes',
        rc=1, contains='IncompleteCommit')
    finalize(root, path, rc=1, contains='ReleaseCheckFailed')  # no receipt yet
    assert release_state(root) == before
    run(root, 'zig-publish', 'build', '--release-plan', path, '--mode', 'none')
    finalize(root, path, contains=f'Warning: initialBase {base} excludes')
    assert set(run(root, 'git', 'tag', '--list').splitlines()) == {'archive', 'v2.4.0'}
    tag = run(root, 'git', 'rev-parse', 'v2.4.0').strip()
    put(root, 'source.txt', 'new unreviewed change\n')
    run(root, 'git', 'commit', '-am', 'fix(release): missing trailers')
    before = release_state(root)
    next_path = '.zig-release/next.json'
    second = plan(root, next_path)
    assert second['base_ref'] == tag and second['proposed_tag'] == 'v2.4.1'
    assert second['changed_paths'] == ['source.txt'] and not second['commits'][0]['complete']
    finalize(root, next_path, rc=1, contains='IncompleteCommit')
    assert release_state(root) == before


def protocol_matrix(base):
    # The consumer must also reject invalid Git data when a saved plan claims completeness.
    for name, changes, valid in [
        ('api-reviewed', {'Change-Class': 'api', 'Docs-Impact': 'review'}, True),
        ('api-unreviewed', {'Change-Class': 'api'}, False),
        ('active-doc', {'Docs-Impact': 'update', 'Affected': 'wiki/active/'}, True),
        ('wrong-path', {'Affected': 'absent.zig'}, False),
        ('bad-class', {'Change-Class': 'unknown'}, False),
        ('unknown-field', {'New-Field': 'unsupported'}, False),
        ('no-note', {'Release-Note': 'no'}, True),
        ('duplicate', {'Verification': 'zig build\nDocs-Impact: review'}, False),
    ]:
        root = base / name
        fixture(root, TRAILERS | changes)
        data = plan(root)
        assert data['commits'][0]['complete'] is valid, name
        data['commits'][0]['complete'] = True
        put(root, PLAN, json.dumps(data))
        review = report(root, rc=0 if valid else 1)
        assert review['blocking'] is not valid, name
        if valid:
            assert any(i.get('rule') == 'verification_claim' and i['command'] == 'zig build'
                       for i in review['unverified']), name


def main(base):
    protocol_matrix(base)
    adoption(base / 'adoption')
    for missing in ('Affected', 'Verification', 'Docs-Impact'):
        root = base / missing
        fixture(root, {key: value for key, value in TRAILERS.items() if key != missing})
        before = release_state(root)
        assert not plan(root)['commits'][0]['complete']
        assert report(root, rc=1)['unverified']
        finalize(root, rc=1, contains='IncompleteCommit')
        assert release_state(root) == before

    root = base / 'reviewed'
    code = fixture(root)
    initial_impact = json.loads(run(root, 'zig-wiki', 'impact', '--format', 'json'))
    assert initial_impact['diff'] == code and initial_impact['affected_pages']
    put(root, 'unowned.zig', '// not yet committed\n')
    pending = json.loads(run(root, 'zig-wiki', 'impact', '--working-tree', '--format', 'json', rc=1))
    assert pending['missing_docs'][0]['path'] == 'unowned.zig'
    (root / 'unowned.zig').unlink()
    bare = base / 'remote.git'
    run(base, 'git', 'init', '--bare', str(bare))
    run(root, 'git', 'remote', 'add', 'origin', str(bare))
    before = release_state(root)
    first = plan(root)
    assert first['base_ref'] is None and first['code_head'] == code
    assert first['commits'][0]['complete'] and first['proposed_tag'] == 'v0.0.1'
    run(root, 'zig-release', 'plan', rc=1, contains='PathAlreadyExists')
    assert release_state(root) == before
    initial = report(root)
    assert initial['affected_pages'] and initial['unverified'] and not initial['blocking']
    import hashlib
    page = root / 'wiki/active/release.md'
    proof = base / 'review.json'
    proof.write_text(json.dumps({'scope': {'range': initial['diff']}, 'references': [{
        'page': 'active/release.md', 'target': 'build.zig', 'decision': 'confirmed',
        'page_sha256': hashlib.sha256(page.read_bytes()).hexdigest(),
    }]}), encoding='utf-8')
    def evidence():
        return json.loads(run(root, 'zig-wiki', 'report', '--planned', '--evidence', str(proof),
                              '--format', 'json'))['evidence']
    assert evidence()['reviewed'] == 1
    put(root, 'wiki/active/release.md', PAGE + '\nA new contract.\n')
    assert evidence()['outdated'] == 1 and evidence()['reviewed'] == 0
    put(root, 'wiki/active/release.md', PAGE)
    original = (root / PLAN).read_bytes()
    for field, value in [('changed_paths', ['source.txt']), ('code_head', '0' * len(code)),
                         ('proposed_tag', 'v0.0.9'), ('base_ref', code)]:
        put(root, PLAN, json.dumps(first | {field: value}))
        finalize(root, rc=1)
        if field in {'changed_paths', 'code_head', 'base_ref'}:
            assert report(root, rc=1)['unverified']
        assert release_state(root) == before
    put(root, PLAN, json.dumps(first | {'repository': 'unrelated'}))
    assert report(root, rc=1)['blocking']
    for key in ('type', 'scope', 'subject'):
        altered = json.loads(original)
        altered['commits'][0][key] = 'fix' if key == 'type' else 'other'
        put(root, PLAN, json.dumps(altered))
        assert report(root, rc=1)['blocking']
    forged = json.loads(original)
    forged['commits'][0]['trailers']['Verification'] = ['never executed']
    put(root, PLAN, json.dumps(forged))
    assert report(root, rc=1)['unverified']
    finalize(root, rc=1, contains='PlanChanged')
    put(root, PLAN, json.dumps(first | {'changelog_preview': 'made up verification'}))
    preview = report(root)
    assert preview.pop('changelog_preview') == 'made up verification'
    initial.pop('changelog_preview')
    assert preview == initial
    finalize(root, rc=1, contains='PlanChanged')
    (root / PLAN).write_bytes(original)

    finalize(root, confirm=False, rc=1, contains='ConfirmationRequired')
    put(root, 'untracked.txt', 'dirty')
    finalize(root, rc=1, contains='DirtyWorkTree')
    (root / 'untracked.txt').unlink()
    finalize(root, rc=1, contains='ReleaseCheckFailed')
    assert not (root / 'zig-out').exists() and release_state(root) == before
    put(root, 'docs/review.md', '# Review\n')
    docs_head = commit(root, 'docs(release): record review', TRAILERS | {'Affected': 'docs/review.md'})
    run(root, 'git', 'tag', 'review-marker')
    after_docs = report(root)
    after_docs.pop('changelog_preview')
    assert after_docs == initial
    run(root, 'zig-publish', 'build', '--mode', 'none')
    run(root, 'zig-publish', 'verify')
    finalize(root, rc=1, contains='ReleaseCheckFailed')  # valid files but no build receipt
    assert json.loads(run(root, 'zig-wiki', 'report', '--planned', '--format', 'json')) == report(root)
    run(root, 'zig-wiki', 'report', '--planned', '--release-plan', PLAN, rc=2)
    run(root, 'zig-publish', 'build', '--planned', '--release-plan', PLAN, rc=2)
    run(root, 'zig-publish', 'build', '--planned', '--mode', 'none')
    run(root, 'zig-publish', 'verify', '--planned')
    receipt = json.loads((root / 'zig-out/zig-publish-receipt.json').read_bytes())
    assert receipt['source']['code_head'] == code
    assert receipt['schema'] == 2
    old_receipt = root / 'zig-out/zig-publish-receipt.json'
    current_receipt = old_receipt.read_bytes()
    old_receipt.write_bytes(current_receipt.replace(b'"schema":2', b'"schema":1', 1))
    run(root, 'zig-publish', 'verify', '--planned', rc=8)
    old_receipt.write_bytes(current_receipt)
    assert len(receipt['artifacts'][0]['sha256']) == 64
    run(root, 'zig-publish', 'verify', '--release-plan', PLAN)
    installed = root / 'dist/app.txt'
    built = installed.read_bytes()
    installed.write_bytes(b'other revision\n')
    finalize(root, rc=1, contains='ReleaseCheckFailed')
    assert run(root, 'git', 'tag', '--list').strip() == 'review-marker'
    installed.write_bytes(built)
    finalize(root)
    tag = run(root, 'git', 'rev-parse', 'v0.0.1').strip()
    assert run(root, 'git', 'rev-parse', 'v0.0.1^').strip() == docs_head
    assert run(root, 'git', 'ls-remote', 'origin') == ''
    assert '0.0.1' in (root / 'build.zig.zon').read_text()
    assert 'install the fixture' in (root / 'CHANGELOG.md').read_text(encoding='utf-8')
    finalize(root, rc=1, contains='StalePlan')

    put(root, 'build.zig', (root / 'build.zig').read_text() + '// new change\n')
    head = commit(root, 'fix(release): adjust the staged asset')
    second = plan(root, '.zig-release/second.json')
    assert second['base_ref'] == tag and second['code_head'] == head
    assert second['changed_paths'] == ['build.zig'] and second['proposed_tag'] == 'v0.0.2'
    assert report(root, '.zig-release/second.json')['affected_pages']
    # The previous build is still a structurally valid app, not evidence for this commit.
    run(root, 'zig-publish', 'verify')
    finalize(root, '.zig-release/second.json', rc=1, contains='ReleaseCheckFailed')
    put(root, 'dirty.txt', 'uncommitted')
    run(root, 'zig-publish', 'build', '--release-plan', '.zig-release/second.json', rc=8)
    (root / 'dirty.txt').unlink()
    run(root, 'zig-publish', 'build', '--release-plan', '.zig-release/second.json', '--mode', 'none')
    run(root, 'zig-publish', 'verify', '--release-plan', '.zig-release/second.json')
    put(root, 'build.zig', (root / 'build.zig').read_text() + '// newer change\n')
    commit(root, 'fix(release): update beyond the reviewed scope')
    after_code = release_state(root)
    finalize(root, '.zig-release/second.json', rc=1, contains='StalePlan')
    assert release_state(root) == after_code

    breaking = base / 'breaking'
    fixture(breaking, TRAILERS | {'Docs-Impact': 'review'})
    put(breaking, 'wiki/active/release.md', PAGE + '\nUpdated contract.\n')
    commit(breaking, 'fix(release)!: change the published contract', TRAILERS | {
        'Change-Class': 'api', 'Docs-Impact': 'update', 'Affected': 'wiki/active/',
        'BREAKING CHANGE': 'update the configuration\n before deploying',
    })
    first = plan(breaking)
    assert first['commits'][0]['complete']
    assert first['commits'][0]['trailers']['BREAKING CHANGE'] == 'update the configuration before deploying'
    assert report(breaking)['unverified']

    incomplete = base / 'incomplete'
    fixture(incomplete)
    put(incomplete, 'source.txt', 'edited\n')
    commit(incomplete, 'fix(release): undocumented change', TRAILERS | {
        'Release-Note': 'no', 'Docs-Impact': 'update', 'Affected': 'source.txt',
    })
    bad = plan(incomplete)
    assert not bad['commits'][0]['complete']  # active page was in a different commit
    assert 'undocumented change' not in bad['changelog_preview']
    assert 'install the fixture' in bad['changelog_preview']
    bad['commits'][0]['complete'] = True
    put(incomplete, PLAN, json.dumps(bad))
    assert report(incomplete, rc=1)['blocking']

    bodyless = base / 'bodyless'
    fixture(bodyless)
    put(bodyless, 'build.zig', (bodyless / 'build.zig').read_text() + '// edit\n')
    run(bodyless, 'git', 'commit', '-am', 'fix(release): omit body', '-m',
        '\n'.join(f'{k}: {v}' for k, v in TRAILERS.items()))
    invalid = plan(bodyless)
    assert not invalid['commits'][0]['complete']
    invalid['commits'][0]['complete'] = True
    put(bodyless, PLAN, json.dumps(invalid))
    assert report(bodyless, rc=1)['blocking']

    stale = base / 'staging'
    fixture(stale)
    put(stale, 'build.zig', 'const std = @import("std");\npub fn build(b: *std.Build) void { b.installFile("source.txt", "new.txt"); }\n')
    commit(stale, 'build(sample): change install destination')
    plan(stale)
    put(stale, 'zig-out/app.txt', 'previous output')
    put(stale, 'dist/app.txt', 'previous install')
    put(stale, 'zig-out/zig-publish-receipt.json', 'previous receipt')
    put(stale, 'zig-out/other.txt', 'unrelated output')
    run(stale, 'zig-publish', 'build', '--planned', rc=8, contains='MissingBuildOutput')
    assert (stale / 'dist/app.txt').read_text() == 'previous install'
    assert (stale / 'zig-out/other.txt').read_text() == 'unrelated output'
    assert not (stale / 'zig-out/zig-publish-receipt.json').exists()
    put(stale, 'zig-publish.json', '{"name":"hello"}')
    for cmd in ('build', 'verify'):
        run(stale, 'zig-publish', cmd, '--planned', rc=8, contains='MissingVersionPolicy')

    nested = base / 'nested'
    fixture(nested)
    put(nested, 'build.zig', 'const std = @import("std");\n'
        'pub fn build(b: *std.Build) void {\n'
        '    const probe = b.addSystemCommand(&.{ "zig", "version" });\n'
        '    probe.expectExitCode(0);\n'
        '    b.getInstallStep().dependOn(&probe.step);\n'
        '    b.installFile("source.txt", "app.txt");\n}\n')
    # The nested compiler can only be found if the publisher exports its directory.
    env = dict(os.environ, ZIG_EXE=shutil.which('zig'), PATH=os.environ.get('SystemRoot', '/nonexistent'))
    # Explicitly select the executable, including when the parent PATH uses a shim.
    assert Path(env['ZIG_EXE']).is_absolute()
    subprocess.run([shutil.which('zig-publish'), 'build', '--mode', 'none'], cwd=nested,
                   env=env, timeout=45, check=True)
    assert (nested / 'dist/app.txt').read_bytes() == (nested / 'source.txt').read_bytes()

    downgrade = base / 'downgrade'
    fixture(downgrade)
    zon = downgrade / 'build.zig.zon'
    put(downgrade, zon.name, zon.read_text().replace('0.0.0', '0.8.0'))
    commit(downgrade, 'build(sample): import existing package', TRAILERS | {'Affected': zon.name})
    state = release_state(downgrade)
    for args in [('patch',), ('plan',), ('0.2.0',), ('plan', '--bump', '0.2.0')]:
        run(downgrade, 'zig-release', *args, rc=1, stdin='y\n', contains='FirstReleaseDowngrade')
        assert release_state(downgrade) == state and not (downgrade / PLAN).exists()
    run(downgrade, 'zig-release', 'plan', '--bump', '0.8.0')
    assert json.loads((downgrade / PLAN).read_bytes())['proposed_tag'] == 'v0.8.0'

    legacy = base / 'legacy'
    fixture(legacy)
    legacy_before = release_state(legacy)
    put(legacy, 'source.txt', 'pending index edit')
    run(legacy, 'git', 'add', 'source.txt')
    run(legacy, 'zig-release', 'patch', stdin='y\n', rc=1, contains='DirtyWorkTree')
    assert run(legacy, 'git', 'show', ':source.txt') == 'pending index edit'
    put(legacy, 'source.txt', 'release artifact\n')
    run(legacy, 'git', 'add', 'source.txt')
    for name in ('build.zig.zon', 'CHANGELOG.md', 'source.txt'):
        path = legacy / name
        original_content = path.read_bytes() if path.exists() else None
        path.write_bytes((original_content or b'') + b'// pending work\n')
        dirty = release_state(legacy)
        run(legacy, 'zig-release', 'patch', stdin='y\n', rc=1, contains='DirtyWorkTree')
        assert release_state(legacy) == dirty
        if original_content is None:
            path.unlink()
        else:
            path.write_bytes(original_content)
    run(legacy, 'zig-release', 'invalid', stdin='y\n', rc=1)
    assert release_state(legacy) == legacy_before
    run(legacy, 'zig-release', 'patch', stdin='n\n')
    assert release_state(legacy) == legacy_before
    with subprocess.Popen(['zig-release', 'patch'], cwd=legacy, stdin=subprocess.PIPE,
                          stdout=subprocess.PIPE, stderr=subprocess.PIPE) as child:
        prompt = b''
        while not prompt.endswith(b'(y/N) '):
            part = child.stdout.read(1)
            assert part, prompt
            prompt += part
        run(legacy, 'git', 'tag', 'v0.1.0')
        out, err = child.communicate(b'y\n', timeout=15)
        assert child.returncode == 1 and b'StalePlan' in err, (out, err)
    assert release_state(legacy)[0] == legacy_before[0]
    run(legacy, 'git', 'tag', '-d', 'v0.1.0')
    run(legacy, 'zig-release', 'patch', stdin='y\n', contains='locally')
    assert run(legacy, 'git', 'tag', '--list').strip() == 'v0.0.1'
    run(legacy, 'zig-release', '0.0.0', stdin='y\n', rc=1)
    big = base / 'large-changelog'
    fixture(big)
    old = 'x' * (1024 * 1024 + 1)
    put(big, 'CHANGELOG.md', old)
    commit(big, 'docs(release): record previous notes', TRAILERS | {'Affected': 'CHANGELOG.md'})
    previous = release_state(big)
    run(big, 'zig-release', 'patch', stdin='y\n', rc=1)
    assert release_state(big) == previous


if __name__ == '__main__':
    with tempfile.TemporaryDirectory(prefix='zig-release-flow-') as directory:
        if os.name == 'nt':
            # Keep the installed compiler cache while redirecting only CLI logs.
            os.environ.setdefault('ZIG_GLOBAL_CACHE_DIR', str(Path(os.environ['LOCALAPPDATA']) / 'zig'))
        elif sys.platform == 'darwin':
            os.environ.setdefault('ZIG_GLOBAL_CACHE_DIR', str(Path.home() / '.cache/zig'))
            os.environ['HOME'] = directory
        os.environ.update(LOCALAPPDATA=directory, XDG_STATE_HOME=directory)
        main(Path(directory))
    print('Release flow passed: commits, per-commit docs, artifact receipts, stale builds, nested Zig, versions, large changelog, no push.')
