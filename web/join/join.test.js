// Copyright The Mumble Developers. All rights reserved.
// Use of this source code is governed by a BSD-style license
// that can be found in the LICENSE file at the root of the
// Mumble source tree or at <https://www.mumble.info/LICENSE>.

'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const vm = require('node:vm');
const join = require('./join.js');

const base = 'https://github.com/densestjarl/mumble/releases/';
function taggedRelease(tag, prerelease = true, asset = 'Mumble-Windows-x64.exe') {
	return {
		tag_name: tag,
		draft: false,
		prerelease,
		assets: [{ name: asset, state: 'uploaded', browser_download_url: base + 'download/' + tag + '/' + asset }],
	};
}

function release(version, prerelease = true, asset = 'Mumble-Windows-x64.exe') {
	return taggedRelease('v' + version, prerelease, asset);
}

test('parses host, port, channel and title', () => {
	assert.deepEqual(join.parseInvite('#voice.example:5000/Lobby/Team%20A?title=Friday%20night'),
		{ host: 'voice.example', port: 5000, channel: ['Lobby', 'Team A'], title: 'Friday night', password: '' });
	assert.deepEqual(join.parseInvite('voice.example'),
		{ host: 'voice.example', port: 64738, channel: [], title: '', password: '' });
	assert.equal(join.parseInvite('mumble://Voice.Example/').host, 'voice.example');
	assert.equal(join.parseInvite('203.0.113.7:443').port, 443);
	assert.equal(join.parseInvite('[2001:db8::1]:5000').host, '[2001:db8::1]');
	assert.equal(join.parseInvite(':s3cret%21@voice.example').password, 's3cret!');
	assert.equal(join.parseInvite('bücher.example').host, 'xn--bcher-kva.example');
});

test('rejects text that is not a server address', () => {
	for (const text of ['', '#', 'voice.example:0', 'voice.example:70000', 'voice.example:port', 'user@voice.example',
		'user:pw@voice.example', 'voice example', 'javascript:alert(1)', '//evil.example', 'a.example/%zz',
		'voice.example/abc%00', 'voice.example?title=%E2%80%AE', 'voice.example/' + 'a'.repeat(4096),
		'voice.example\\@evil.example', 'voice.example:1:2', '<script>']) {
		assert.equal(join.parseInvite(text), null, text);
	}
});

test('builds the link the client is registered for', () => {
	assert.equal(join.mumbleUrl(join.parseInvite('voice.example')), 'mumble://voice.example/?version=1.2.0');
	assert.equal(join.mumbleUrl(join.parseInvite(':p w@voice.example:5000/Lobby/Team%20A?title=Friday+night%20%26+more')),
		'mumble://:p%20w@voice.example:5000/Lobby/Team%20A/?title=Friday%20night%20%26%20more&version=1.2.0');
});

test('an invite survives being shared and opened again', () => {
	const invite = { host: 'voice.example', port: 5000, channel: ['Lobby', 'A&B #1'], title: 'Fünf?', password: 'a/b@c' };
	const shared = join.inviteUrl('https://join.example/index.html?x=1#old', invite);
	assert.ok(shared.startsWith('https://join.example/index.html#'));
	assert.deepEqual(join.parseInvite(new URL(shared).hash), invite);
	assert.equal(join.inviteUrl('https://join.example/', join.parseInvite('voice.example')),
		'https://join.example/#voice.example');
});

test('detects the platform', () => {
	assert.equal(join.detectPlatform('Mozilla/5.0 (Windows NT 10.0; Win64; x64)'), 'windows');
	assert.equal(join.detectPlatform('Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)'), 'macos');
	assert.equal(join.detectPlatform('Mozilla/5.0 (X11; Ubuntu; Linux x86_64)'), 'linux');
	assert.equal(join.detectPlatform('Mozilla/5.0 (Linux; Android 15; Pixel 9)'), 'mobile');
	assert.equal(join.detectPlatform('Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X)'), 'ios');
	assert.equal(join.detectPlatform('Mozilla/5.0 (iPad; CPU OS 17_0)'), 'ios');
	assert.equal(join.detectPlatform('Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)', 5), 'ios');
	assert.equal(join.detectPlatform(undefined), 'other');
});

test('Noble Chat preserves the complete invite and escapes each channel exactly once', () => {
	const fragment = '#:p%2B%40ss@[2001:db8::1]:4000/Team%2FA/Games%20%26%20fun?title=Friday+night';
	const invite = join.parseInvite(fragment);
	const link = join.nobleChatUrl(invite);
	assert.equal(link, 'noblechat://:p%2B%40ss@[2001:db8::1]:4000/Team%2FA/Games%20%26%20fun/'
		+ '?title=Friday%20night&version=1.2.0');
	assert.deepEqual(join.parseInvite(link), invite);
	assert.deepEqual(join.parseInvite(join.mumbleUrl(invite)), invite);
	assert.equal(join.parseInvite('#voice.example/Rooms/%2e%2e/Other'), null);
});

test('an iPhone offers both clients without desktop downloads, fetches or automatic navigation', () => {
	const html = fs.readFileSync(path.join(__dirname, 'index.html'), 'utf8');
	const elements = new Map([...html.matchAll(/id="([^"]+)"/g)].map(([, id]) => [id, { addEventListener() {} }]));
	vm.runInNewContext(fs.readFileSync(path.join(__dirname, 'page.js'), 'utf8'), {
		self: { MumbleJoin: join },
		location: { hash: '#voice.example/Lobby/Team%20A' },
		document: { getElementById: (id) => elements.get(id) },
		window: { addEventListener() {} },
		navigator: { userAgent: 'iPhone' },
	});
	assert.equal(elements.get('invite').hidden, false);
	assert.equal(elements.get('invite-channel').textContent, 'Lobby › Team A');
	assert.equal(elements.get('install-step').hidden, true);
	assert.equal(elements.get('join').href, 'noblechat://voice.example/Lobby/Team%20A/?version=1.2.0');
	assert.equal(elements.get('ios-options').hidden, false);
	assert.equal(elements.get('other-client').href, 'mumble://voice.example/Lobby/Team%20A/?version=1.2.0');
});

test('picks the newest complete release and prefers stable ones', () => {
	const asset = ['Mumble-Windows-x64.exe'];
	assert.equal(join.pickDownload([release('1.7.9'), release('1.7.100'), release('1.7.11')], asset).name, '1.7.100');
	assert.equal(join.pickDownload([release('1.7.100'), release('1.7.50', false), release('1.7.40', false)], asset).name,
		'1.7.50');
	assert.equal(join.pickDownload([release('1.7.100', true, 'Mumble-macOS-arm64.zip'), release('1.7.9')], asset).name,
		'1.7.9');
	assert.equal(join.pickDownload([release('1.7.9')], asset).url, base + 'download/v1.7.9/' + asset[0]);
});

test('uses the first package in the list that a release has', () => {
	const assets = join.PACKAGES.macos.assets;
	// List the archive before the disk image in the release to confirm PACKAGES order wins.
	const both = release('1.7.20', true, assets[1]);
	both.assets.push(release('1.7.20', true, assets[0]).assets[0]);
	assert.equal(join.pickDownload([both], assets).asset, 'Mumble-macOS-arm64.dmg');
	assert.equal(join.pickDownload([release('1.7.9', true, assets[1])], assets).asset, 'Mumble-macOS-arm64.zip');
	// A stable release with only the archive still beats a preview with the disk image.
	const picked = join.pickDownload([both, release('1.7.9', false, assets[1])], assets);
	assert.deepEqual([picked.name, picked.asset], ['1.7.9', 'Mumble-macOS-arm64.zip']);
});

test('ignores drafts, odd tags and foreign download links', () => {
	const asset = ['Mumble-Windows-x64.exe'];
	const draft = { ...release('1.7.9'), draft: true };
	const oddTags = ['master-preview', 'v1.7.100-rc1', 'v1.07.1', 'release-v1.7.200', 'v1.7.9.1']
		.map((tag) => taggedRelease(tag));
	const foreign = release('1.7.9');
	foreign.assets[0].browser_download_url = 'https://evil.example/' + asset[0];
	const pending = release('1.7.9');
	pending.assets[0].state = 'new';
	for (const feed of [[draft], ...oddTags.map((item) => [item]), [foreign], [pending], [], null,
		{ message: 'rate limit' }, [null]]) {
		assert.equal(join.pickDownload(feed, asset), null);
	}
});

test('follows the client update checker', () => {
	const source = fs.readFileSync(path.join(__dirname, '../../src/mumble/ReleaseUpdate.cpp'), 'utf8');
	const repoMatch = /QString repository\(\) \{\s*return QStringLiteral\("([^"]+)"\);/.exec(source);
	assert.ok(repoMatch, 'expected ReleaseUpdate::repository()');
	assert.equal(join.RELEASES_PAGE, 'https://github.com/' + repoMatch[1] + '/releases');
	assert.equal(join.RELEASES_API, 'https://api.github.com/repos/' + repoMatch[1] + '/releases?per_page=30');
	const clientAssets = [...source.matchAll(/return QStringLiteral\("(Mumble-[^"]+)"\);/g)].map((match) => match[1]);
	assert.ok(clientAssets.length > 0, 'expected client package asset names');
	for (const name of clientAssets) {
		assert.ok(Object.values(join.PACKAGES).some((pack) => pack.assets.includes(name)), name);
	}
});
