import Foundation

enum DesktopStealthScript {
    // Kept so DesktopWebView.swift compiles until it switches to native preferredContentMode = .desktop (customUserAgent = nil).
    static let macOSSafariUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/27.0.1 Safari/605.1.15"

    /// Minimal desktop-viewport helper that avoids tampering with browser fingerprints
    /// or running inside iframes/captcha widgets so Cloudflare Turnstile verification can succeed.
    static let script = """
    (function() {
        'use strict';

        // 1. Exit inside any iframe (protects Turnstile / hCaptcha / reCAPTCHA frames).
        try {
            if (window.top !== window.self) return;
        } catch (e) {
            return;
        }

        // 2. Exit on verification or challenge hosts and paths.
        const host = (location.hostname || '').toLowerCase();
        const path = (location.pathname || '').toLowerCase();
        const blockedHostSuffixes = [
            'challenges.cloudflare.com',
            'cloudflare.com',
            'hcaptcha.com',
            'recaptcha.net',
            'arkoselabs.com',
            'funcaptcha.com'
        ];
        if (blockedHostSuffixes.some(d => host === d || host.endsWith('.' + d))) return;
        if (path.startsWith('/cdn-cgi/')) return;
        if ((host === 'google.com' || host.endsWith('.google.com')) && path.includes('/recaptcha')) return;

        // 3. Detect embedded verification widgets on regular pages (e.g., download gates).
        const hasVerificationWidget = () => {
            return Boolean(document.querySelector(
                '.cf-turnstile, ' +
                '[data-sitekey], ' +
                'input[name="cf-turnstile-response"], ' +
                'iframe[src*="challenges.cloudflare.com"], ' +
                'script[src*="challenges.cloudflare.com"], ' +
                'script[src*="cdn-cgi/challenge-platform"], ' +
                '.h-captcha, ' +
                'iframe[src*="hcaptcha.com"], ' +
                '.g-recaptcha, ' +
                'iframe[src*="recaptcha"], ' +
                '#challenge-form, ' +
                '#cf-challenge-running'
            ));
        };

        // 4. Only adjust desktop viewport scaling when no verification widget is present.
        //    Avoid overriding Navigator.prototype, Screen.prototype, ontouchstart, or window.matchMedia.
        const DESKTOP_WIDTH = 1440;
        const enforceViewport = () => {
            if (!document.head) return;
            if (hasVerificationWidget()) return;

            let meta = document.querySelector('meta[name="viewport"]');
            if (!meta) {
                meta = document.createElement('meta');
                meta.name = 'viewport';
                document.head.appendChild(meta);
            }
            meta.setAttribute(
                'content',
                'width=' + DESKTOP_WIDTH + ', initial-scale=0.27, minimum-scale=0.2, maximum-scale=5.0, user-scalable=yes'
            );
        };

        if (document.readyState === 'loading') {
            document.addEventListener('DOMContentLoaded', enforceViewport, { once: true });
        } else {
            enforceViewport();
        }
    })();
    """
}
