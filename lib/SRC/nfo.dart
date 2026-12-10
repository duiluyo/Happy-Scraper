import 'models.dart';

// ═══════════════════════ NFO ═══════════════════════

String xmlEscape(String s) => s
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;');

String buildNfo(Movie m, [List<String> extraTags = const []]) {
  final year = m.date.length >= 4 ? m.date.substring(0, 4) : '';
  final b = StringBuffer();
  b.writeln('<?xml version="1.0" encoding="utf-8" standalone="yes"?>');
  b.writeln('<movie>');
  b.writeln('  <title>${xmlEscape('${m.num} ${m.displayTitle}')}</title>');
  b.writeln('  <originaltitle>${xmlEscape(m.title)}</originaltitle>');
  b.writeln('  <sorttitle>${xmlEscape(m.num)}</sorttitle>');
  b.writeln('  <num>${xmlEscape(m.num)}</num>');
  b.writeln('  <uniqueid type="num" default="true">${xmlEscape(m.num)}</uniqueid>');
  if (year.isNotEmpty) {
    b.writeln('  <year>$year</year>');
    b.writeln('  <premiered>${xmlEscape(m.date)}</premiered>');
    b.writeln('  <releasedate>${xmlEscape(m.date)}</releasedate>');
  }
  if (m.runtime > 0) b.writeln('  <runtime>${m.runtime}</runtime>');
  if (m.studio.isNotEmpty) b.writeln('  <studio>${xmlEscape(m.studio)}</studio>');
  if (m.director.isNotEmpty) {
    b.writeln('  <director>${xmlEscape(m.director)}</director>');
  }
  if (m.series.isNotEmpty) b.writeln('  <set>${xmlEscape(m.series)}</set>');
  for (final g in m.genres) {
    b.writeln('  <genre>${xmlEscape(g)}</genre>');
    b.writeln('  <tag>${xmlEscape(g)}</tag>');
  }
  for (final t in extraTags) {
    b.writeln('  <tag>${xmlEscape(t)}</tag>');
  }
  for (final a in m.actors) {
    b.writeln('  <actor>');
    b.writeln('    <name>${xmlEscape(a)}</name>');
    b.writeln('    <type>Actor</type>');
    b.writeln('  </actor>');
  }
  for (final u in m.urls) {
    b.writeln('  <website>${xmlEscape(u)}</website>');
  }
  b.writeln('</movie>');
  return b.toString();
}
