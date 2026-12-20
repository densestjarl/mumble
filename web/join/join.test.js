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

function renderPage(userAgent, maxTouchPoints = 0, hash = '#voice.example/Lobby/Team%20A') {
	const html = fs.readFileSync(path.join(__dirname, 'index.html'), 'utf8');
	const elements = new Map([...html.matchAll(/<[^>]+ id="([^"]+)"[^>]*>/g)].map(([tag, id]) => [id, {
		value: '', hidden: /\bhidden\b/.test(tag),
		addEventListener(event, handler) { this[event] = handler; },
	}]));
	const navigate = () => assert.fail('Navigation requires a click');
	const location = {
		hash, get href() { return 'https://join.example/' + hash; },
		set href(value) { navigate(); }, assign: navigate, replace: navigate,
	};
	const requests = [];
	vm.runInNewContext(fs.readFileSync(path.join(__dirname, 'page.js'), 'utf8'), {
		self: { MumbleJoin: join },
		location,
		document: { getElementById: (id) => elements.get(id) },
		window: { addEventListener() {}, location },
		navigator: { userAgent, maxTouchPoints },
		fetch(url) {
			requests.push(url);
			return Promise.resolve({ ok: false });
		},
	});
	return { element: (id) => elements.get(id), requests };
}

test('iPhone and iPad offer both clients without desktop downloads or automatic navigation', () => {
	for (const [agent, touches] of [['iPhone', 1], ['Macintosh', 5]]) {
		const { element, requests } = renderPage(agent, touches);
		assert.deepEqual(requests, []);
		assert.equal(element('invite').hidden, false);
		assert.equal(element('invite-channel-row').hidden, false);
		assert.equal(element('invite-channel').textContent, 'Lobby › Team A');
		assert.equal(element('install-step').hidden, true);
		assert.equal(element('join').textContent, 'Open in Noble Chat');
		assert.equal(element('join').href, 'noblechat://voice.example/Lobby/Team%20A/?version=1.2.0');
		assert.equal(element('ios-options').hidden, false);
		assert.equal(element('other-client').href, 'mumble://voice.example/Lobby/Team%20A/?version=1.2.0');
	}
});

test('desktop and Android keep their original actions and release lookup policy', () => {
	for (const [agent, touches] of [['Windows', 10], ['Macintosh', 0], ['Linux', 0], ['Android', 5]]) {
		const { element, requests } = renderPage(agent, touches, '#voice.example');
		assert.equal(element('install-step').hidden, false);
		assert.equal(element('ios-options').hidden, true);
		assert.equal(element('invite-channel-row').hidden, true);
		assert.equal(element('join').href, 'mumble://voice.example/?version=1.2.0');
		assert.deepEqual(requests, agent === 'Android' ? [] : [join.RELEASES_API]);
	}
});

test('builder validates the final link and clears stale results after an invalid edit', () => {
	const { element } = renderPage('iPhone', 1, '');
	element('b-host').value = 'voice.example';
	for (const [field, value] of [['title', 'X\u202eY'], ['title', 'X\u0007Y'], ['password', '@'.repeat(1500)],
		['channel', 'Rooms/../Other'], ['channel', 'Room/'.repeat(65)], ['channel', '\ud800'], ['title', '\ud800']]) {
		element('builder-form').input();
		assert.equal(element('b-link').value, 'https://join.example/#voice.example');
		element('b-' + field).value = value;
		element('builder-form').input();
		assert.equal(element('b-result').hidden, true);
		assert.equal(element('b-error').hidden, false);
		assert.equal(element('b-link').value, '');
		element('b-' + field).value = '';
	}
	element('b-title').value = 'Game night';
	element('b-password').value = 'a/b@c';
	element('builder-form').input();
	assert.equal(element('b-link').value, 'https://join.example/#:a%2Fb%40c@voice.example?title=Game%20night');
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
