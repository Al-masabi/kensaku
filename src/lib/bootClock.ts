/** When the app's script began to run, as Unix time in ms.
 *
 * Imported first in `main.tsx`: modules run in import order, so this is before
 * React, the locales and the rest of the bundle are evaluated. */
export const scriptStarted = Date.now();
