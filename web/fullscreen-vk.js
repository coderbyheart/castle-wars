/**
 * fullscreen-vk.js — Android Chrome virtual-keyboard fix for the Godot
 * web export. Injected into the exported index.html by build.sh (after the
 * engine script), because the export overwrites index.html on every build.
 *
 * The engine inserts its hidden <input>/<textarea> — the on-screen
 * keyboard's text target — as *siblings* of the canvas, but requests
 * fullscreen *on the canvas* itself.  In fullscreen the keyboard elements
 * then live outside the fullscreen element, so Android Chrome either shows
 * no keyboard at all or shows one whose text reaches nothing.
 *
 * Fix: wrap the canvas in a plain div (same flow position, no layout
 * change) and make every fullscreen request target the wrapper instead.
 * The keyboard elements are inserted directly before the canvas, so they
 * end up inside the fullscreen element and work normally.
 *
 * The engine's JS objects (GodotDisplayScreen etc.) are closure-private
 * and cannot be patched, so its fullscreen bookkeeping — which compares
 * document.fullscreenElement against its canvas — is fixed at the DOM
 * level instead: the document reports the canvas as the fullscreen
 * element whenever the wrapper really is, and fullscreenchange events of
 * the wrapper are re-dispatched as if they came from the canvas (the
 * engine drops events whose target is not the canvas).
 */
(function () {
	'use strict';

	var canvas = document.getElementById('canvas');
	if (!canvas || (canvas.parentElement && canvas.parentElement.id === 'canvas-wrap')) {
		return;
	}

	var wrap = document.createElement('div');
	wrap.id = 'canvas-wrap';
	wrap.style.touchAction = 'none';   // same gesture blocking as the body
	canvas.parentNode.insertBefore(wrap, canvas);
	wrap.appendChild(canvas);

	// whatever fullscreen variant the engine calls on the canvas, make it
	// fullscreen the wrapper instead
	['requestFullscreen', 'webkitRequestFullscreen', 'webkitRequestFullScreen',
		'mozRequestFullScreen', 'mozRequestFullscreen', 'msRequestFullscreen',
	].forEach(function (name) {
		canvas[name] = function () {
			var fn = wrap.requestFullscreen || wrap.webkitRequestFullscreen ||
				wrap.mozRequestFullScreen || wrap.msRequestFullscreen;
			return fn ? fn.call(wrap) : Promise.reject(new Error('fullscreen not available'));
		};
	});

	// make the document report the canvas whenever the wrapper is the real
	// fullscreen element — the engine's isFullscreen(), exitFullscreen()
	// and canvas sizing then behave exactly as before
	['fullscreenElement', 'webkitFullscreenElement', 'mozFullscreenElement', 'msFullscreenElement'].forEach(function (name) {
		var d = Object.getOwnPropertyDescriptor(Document.prototype, name);
		if (!d || !d.get) {
			return;
		}
		Object.defineProperty(document, name, {
			configurable: true,
			get: function () {
				var elem = d.get.call(document);
				return elem === wrap ? canvas : elem;
			},
		});
	});

	// relay the wrapper's fullscreen transitions as canvas events: the
	// engine's handler ignores any event whose target is not the canvas.
	// The capture listener runs before the engine's own listener, so the
	// raw wrapper-targeted event never reaches it.
	document.addEventListener('fullscreenchange', function (evt) {
		if (evt.target !== wrap) {
			return;
		}
		evt.stopImmediatePropagation();
		canvas.dispatchEvent(new Event('fullscreenchange', { bubbles: true }));
	}, true);
})();
