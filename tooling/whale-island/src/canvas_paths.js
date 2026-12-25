/**
 * Append a rounded rectangle of the island's texture kind: nonnegative size
 * and one circular radius. Don't begin the path, fill it or change styles.
 *
 * Canvas roundRect is not available in older Android WebView / WebKit.
 * arcTo can describe this same geometry without patching browser prototypes.
 */
export function roundedRectPath(ctx, x, y, width, height, radius) {
  if (![x, y, width, height, radius].every(Number.isFinite) || width < 0 || height < 0 || radius < 0) {
    throw new RangeError('roundedRectPath requires finite coordinates and nonnegative size/radius');
  }
  if (typeof ctx.roundRect === 'function') {
    ctx.roundRect(x, y, width, height, radius);
    return;
  }
  const r = Math.min(radius, width / 2, height / 2);
  if (r === 0) {
    ctx.rect(x, y, width, height);
    return;
  }
  const right = x + width;
  const bottom = y + height;
  ctx.moveTo(x + r, y);
  ctx.arcTo(right, y, right, bottom, r);
  ctx.arcTo(right, bottom, x, bottom, r);
  ctx.arcTo(x, bottom, x, y, r);
  ctx.arcTo(x, y, right, y, r);
  ctx.closePath();
}
