// Copyright The Mumble Developers. All rights reserved.
// Use of this source code is governed by a BSD-style license
// that can be found in the LICENSE file at the root of the
// Mumble source tree or at <https://www.mumble.info/LICENSE>.

// Logic of the invite page. It has no dependencies and also loads in Node for the tests.
//
// An invite is the part of a mumble:// link after the scheme, carried in the page's fragment:
//   https://join.example/#voice.example:64738/Lobby?title=My%20community
// Browsers do not send the fragment to the web server, so the page can be hosted anywhere
// without the host learning which servers people join.

(function (root) {
	'use strict';

	const REPOSITORY = 'densestjarl/mumble';
	const RELEASES_PAGE = 'https://github.com/' + REPOSITORY + '/releases';
	const RELEASES_API = 'https://api.github.com/repos/' + REPOSITORY + '/releases?per_page=30';
	const DEFAULT_PORT = 64738;

	// Mirrors ReleaseUpdate::assetForPlatform in the client. Of several packages, the first
	// one in this list that a release has is used; releases gained the macOS disk image later.
	const PACKAGES = {
		windows: { assets: ['Mumble-Windows-x64.exe'], label: 'Windows', requires: 'Windows 10 or newer, 64-bit' },
		macos: {
			assets: ['Mumble-macOS-arm64.dmg', 'Mumble-macOS-arm64.zip'],
			label: 'macOS',
			requires: 'Apple Silicon, macOS 15 or newer',
		},
		linux: { assets: ['Mumble-Ubuntu-24.04-amd64.deb'], label: 'Ubuntu', requires: 'Ubuntu 24.04, 64-bit' },
	};

	const INVITE = /^(?::([^@/?#]*)@)?(\[[0-9A-Fa-f:.]+\]|[^:/?#@[\]\s]+)(?::([0-9]{1,5}))?(\/[^?#]*)?(?:\?([^#]*))?$/;

	function normalizeHost(host) {
		try {
			// The URL parser validates the name and converts international names to ASCII.
			const url = new URL('https://' + host + '/');
			return url.username || url.password || url.port || url.pathname !== '/' ? null : url.hostname;
		} catch (error) {
			return null;
		}
	}

	// Returns { host, port, channel, title, password } or null when the text is not a usable invite.
	function parseInvite(fragment) {
		const text = String(fragment || '').replace(/^#/, '').replace(/^(?:mumble|noblechat):\/\//i, '');
		if (text.length > 4096) {
			return null;
		}
		const match = INVITE.exec(text);
		if (!match) {
			return null;
		}
		const host = normalizeHost(match[2]);
		const port = match[3] === undefined ? DEFAULT_PORT : Number(match[3]);
		if (!host || port < 1 || port > 65535) {
			return null;
		}
		let channel, password, title;
		try {
			// Split before decoding. A literal slash in a name is not a channel boundary.
			channel = (match[4] || '').split('/').filter(Boolean).map(decodeURIComponent);
			if (channel.length > 64 || channel.some((name) => name === '.' || name === '..')) {
				return null;
			}
			password = decodeURIComponent(match[1] || '');
			title = Array.from((new URLSearchParams(match[5] || '').get('title') || '').trim()).slice(0, 80).join('');
			if ([title, ...channel].some((value) => /[\p{Cc}\p{Bidi_Control}]/u.test(value))) {
				return null;
			}
		} catch (error) {
			return null;
		}
		const invite = { host, port, channel, title, password };
		return nobleChatUrl(invite).length <= 4096 ? invite : null;
	}

	function authority(invite) {
		return invite.host + (invite.port === DEFAULT_PORT ? '' : ':' + invite.port);
	}

	function channelPath(invite) {
		return invite.channel.length ? '/' + invite.channel.map(encodeURIComponent).join('/') : '';
	}

	// The link the installed client is registered for.
	function mumbleUrl(invite) {
		const query = new URLSearchParams();
		if (invite.title) {
			query.set('title', invite.title);
		}
		query.set('version', '1.2.0');
		const login = invite.password ? ':' + encodeURIComponent(invite.password) + '@' : '';
		// The client reads the query with QUrlQuery::queryItemValue (default PrettyDecoded),
		// which does not treat "+" as a space and leaves URLSearchParams-encoded punctuation
		// (such as !, ', (, ), +) percent-encoded until the client reads title with FullyDecoded.
		return 'mumble://' + login + authority(invite) + channelPath(invite) + '/?'
			+ query.toString().replace(/\+/g, '%20');
	}

	// Target Noble Chat explicitly when multiple clients claim mumble://.
	function nobleChatUrl(invite) {
		return mumbleUrl(invite).replace(/^mumble:/, 'noblechat:');
	}

	// The https link to share. pageUrl is the address this page is served from.
	function inviteUrl(pageUrl, invite) {
		const login = invite.password ? ':' + encodeURIComponent(invite.password) + '@' : '';
		const title = invite.title ? '?title=' + encodeURIComponent(invite.title) : '';
		return String(pageUrl).replace(/[#?].*$/, '') + '#' + login + authority(invite) + channelPath(invite) + title;
	}

	function detectPlatform(userAgent, maxTouchPoints = 0) {
		const agent = String(userAgent || '');
		// iPadOS Safari can request the desktop site with a Mac user agent.
		if (/iPhone|iPad|iPod/i.test(agent) || (/Macintosh/i.test(agent) && maxTouchPoints > 1)) {
			return 'ios';
		}
		if (/Android/i.test(agent)) {
			return 'mobile';
		}
		if (/Windows/i.test(agent)) {
			return 'windows';
		}
		if (/Macintosh|Mac OS X/i.test(agent)) {
			return 'macos';
		}
		if (/Linux|X11/i.test(agent)) {
			return 'linux';
		}
		return 'other';
	}

	function parseVersion(tag) {
		const match = /^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$/.exec(String(tag));
		return match ? match.slice(1).map(Number) : null;
	}

	function newer(a, b) {
		for (let i = 0; i < 3; ++i) {
			if (a[i] !== b[i]) {
				return a[i] > b[i];
			}
		}
		return false;
	}

	// Picks the newest release that has one of the packages, preferring stable releases over
	// previews. Within a release, the first listed package wins. Like the client, it only
	// accepts download links below this repository's release page.
	function pickDownload(releases, assets) {
		let best = null;
		for (const release of Array.isArray(releases) ? releases : []) {
			const version = release && release.draft === false ? parseVersion(release.tag_name) : null;
			if (!version) {
				continue;
			}
			const base = RELEASES_PAGE + '/download/' + release.tag_name + '/';
			const offered = Array.isArray(release.assets) ? release.assets : [];
			const asset = assets.find((name) => offered.some((item) => item && item.name === name
				&& item.state === 'uploaded' && item.browser_download_url === base + name));
			const stable = release.prerelease === false;
			if (asset && (!best || (stable && !best.stable) || (stable === best.stable && newer(version, best.version)))) {
				best = { version, stable, asset, url: base + asset, name: version.join('.') };
			}
		}
		return best;
	}

	const api = {
		DEFAULT_PORT, PACKAGES, RELEASES_API, RELEASES_PAGE,
		authority, detectPlatform, inviteUrl, mumbleUrl, nobleChatUrl, parseInvite, pickDownload,
	};
	if (typeof module === 'object' && module.exports) {
		module.exports = api;
	} else {
		root.MumbleJoin = api;
	}
})(typeof self === 'undefined' ? this : self);
