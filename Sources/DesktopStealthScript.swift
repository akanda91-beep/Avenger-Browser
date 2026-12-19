import Foundation

enum DesktopStealthScript {
    // Current macOS Safari desktop User-Agent (matches WebKit natively)
    static let macOSSafariUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/27.0.1 Safari/605.1.15"

    static let script = """
    (function() {
        const DESKTOP_WIDTH = 1440;
        const DESKTOP_HEIGHT = 900;

        const defineProp = (obj, prop, value) => {
            try {
                Object.defineProperty(obj, prop, {
                    get: () => value,
                    configurable: true
                });
            } catch (e) {}
        };

        // 1. Spoof Navigator to match a desktop Mac
        defineProp(Navigator.prototype, 'platform', 'MacIntel');
        defineProp(Navigator.prototype, 'maxTouchPoints', 0);
        defineProp(Navigator.prototype, 'vendor', 'Apple Computer, Inc.');
        defineProp(Navigator.prototype, 'hardwareConcurrency', 8);
        defineProp(Navigator.prototype, 'standalone', undefined);

        // 2. Spoof Screen & Window metrics (Retina MacBook proportions)
        defineProp(Screen.prototype, 'width', DESKTOP_WIDTH);
        defineProp(Screen.prototype, 'height', DESKTOP_HEIGHT);
        defineProp(Screen.prototype, 'availWidth', DESKTOP_WIDTH);
        defineProp(Screen.prototype, 'availHeight', DESKTOP_HEIGHT - 25);
        defineProp(window, 'outerWidth', DESKTOP_WIDTH);
        defineProp(window, 'outerHeight', DESKTOP_HEIGHT);
        defineProp(window, 'devicePixelRatio', 2);

        // 3. Remove touch event detection ('ontouchstart' in window)
        try { delete window.ontouchstart; } catch (e) {}
        try { delete Document.prototype.ontouchstart; } catch (e) {}
        try { delete HTMLElement.prototype.ontouchstart; } catch (e) {}

        // 4. Spoof CSS/JS media queries to report mouse + hover desktop
        const originalMatchMedia = window.matchMedia.bind(window);
        window.matchMedia = function(query) {
            const q = query.toLowerCase();
            if (q.includes('pointer: coarse') || q.includes('any-pointer: coarse') || q.includes('hover: none')) {
                return {
                    matches: false,
                    media: query,
                    onchange: null,
                    addListener: () => {},
                    removeListener: () => {},
                    addEventListener: () => {},
                    removeEventListener: () => {},
                    dispatchEvent: () => false
                };
            }
            if (q.includes('pointer: fine') || q.includes('hover: hover')) {
                return {
                    matches: true,
                    media: query,
                    onchange: null,
                    addListener: () => {},
                    removeListener: () => {},
                    addEventListener: () => {},
                    removeEventListener: () => {},
                    dispatchEvent: () => false
                };
            }
            return originalMatchMedia(query);
        };

        // 5. Lock desktop viewport so iPhone 12's 390pt width doesn't trigger mobile CSS
        const enforceViewport = () => {
            if (!document.head) return;
            let meta = document.querySelector('meta[name="viewport"]');
            if (!meta) {
                meta = document.createElement('meta');
                meta.name = 'viewport';
                document.head.appendChild(meta);
            }
            meta.setAttribute('content', 'width=' + DESKTOP_WIDTH + ', initial-scale=0.27, minimum-scale=0.2, maximum-scale=5.0, user-scalable=yes');
        };

        if (document.readyState === 'loading') {
            document.addEventListener('DOMContentLoaded', enforceViewport);
        } else {
            enforceViewport();
        }
    })();
    """
}
