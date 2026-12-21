"""Import the Android reviewed registry as metadata, without fetching any content.

Usage: python Scripts/import_reviewed_sources.py path/to/ReviewedPublicSources.kt
The strict grammar fails if Android adds a field this importer does not understand.
"""
from pathlib import Path
import hashlib, json, re, sys

source = Path(sys.argv[1])
raw = source.read_text(encoding='utf-8')
pattern = re.compile(r'^\s*"([^"\n]+)" to ReviewedPublicSource\("([^"\n]+)", "([^"\n]+)", "([^"\n]+)", "([^"\n]+)", ([0-9]+)L, "([^"\n]+)", "([^"\n]+)", (null|"[^"\n]+"), setOf\(([^\n]*)\)\),?\s*$')
rows = []
for line in raw.splitlines():
    if ' to ReviewedPublicSource(' not in line: continue
    match = pattern.fullmatch(line)
    if not match: raise ValueError('Unsupported registry row')
    url, ident, sector, license, terms, ttl, region, language, published, topics = match.groups()
    topics = json.loads('[' + topics + ']')
    rows.append((url, ident, sector, license, terms, int(ttl), region, language, json.loads(published), topics))
assert rows and len({r[0] for r in rows}) == len(rows)
assert 'const val REGISTRY_VERSION = 1' in raw and 'const val MAX_PREPARED_SOURCES = 8' in raw and 'const val PREFERRED_REGION = "KR"' in raw
def quote(s): return json.dumps(s, ensure_ascii=False)
lines = ['import Foundation', '', '/// Metadata imported from Android ReviewedPublicSources, not a fresh terms review.',
         '/// Exact URLs only; candidate sources and arbitrary domain matching are absent.',
         'public struct ReviewedPublicSource: Equatable, Sendable {',
         '    public let id: String, sector: String, license: String, termsURL: String',
         '    public let ttlMS: Int64, region: String, language: String, publishedAt: String?',
         '    public let topicTerms: Set<String>', '}', '', 'public enum ReviewedPublicSources {',
         '    public static let registryVersion = 1, maxPreparedSources = 8',
         '    public static let preferredRegion = "KR"',
         f'    public static let androidRegistrySHA256 = "{hashlib.sha256(source.read_bytes()).hexdigest()}"',
         '    public static let sources: [String: ReviewedPublicSource] = [']
for url, ident, sector, license, terms, ttl, region, language, published, topics in rows:
    values = [f'id: {quote(ident)}', f'sector: {quote(sector)}', f'license: {quote(license)}', f'termsURL: {quote(terms)}',
              f'ttlMS: {ttl}', f'region: {quote(region)}', f'language: {quote(language)}',
              'publishedAt: ' + (quote(published) if published else 'nil'), 'topicTerms: [' + ', '.join(map(quote, topics)) + ']']
    lines.append('        ' + quote(url) + ': .init(' + ', '.join(values) + '),')
lines += ['    ]', '    public static var availableInterests: Set<String> { Set(sources.values.map(\\.sector)) }',
          '    public static func source(_ url: String) -> ReviewedPublicSource? { sources[url] }', '}', '']
target = Path(__file__).resolve().parents[1]/'Sources/TanosiCore/ReviewedPublicSources.swift'
target.write_text('\n'.join(lines), encoding='utf-8')
print(f'Imported {len(rows)} exact reviewed URLs to {target.name}')
