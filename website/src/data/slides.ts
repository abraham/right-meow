export function normalizeBase(baseUrl = '/'): string {
  return baseUrl.endsWith('/') ? baseUrl : `${baseUrl}/`;
}

export function slideHref(slideNumber: number, baseUrl = '/'): string {
  const base = normalizeBase(baseUrl);
  return slideNumber <= 1 ? base : `${base}${slideNumber}`;
}

export function assetHref(assetPath: string, baseUrl = '/'): string {
  const base = normalizeBase(baseUrl);
  return `${base}${assetPath.replace(/^\/+/, '')}`;
}
