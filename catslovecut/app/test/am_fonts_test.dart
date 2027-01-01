import 'package:flutter_test/flutter_test.dart';
import 'package:catslovecut/am_fonts.dart';

void main() {
  test('reads and names font ids as AM does', () {
    final p = parseFontId(
      'googlefonts?name=Roboto Condensed&weight=700&italic=1',
    )!;
    expect(
      (p.family, p.weight, p.italic, p.imported),
      ('Roboto Condensed', 700, true, false),
    );
    expect(
      parseFontId('googlefonts?name=Lobster')!.weight,
      400,
      reason: 'weight defaults to 400',
    );
    expect(parseFontId('systemfonts?name=X'), isNull);
    expect(parseFontId('imported?name=My Font.otf')!.imported, isTrue);
    expect(fontDisplayName('Arimo', 400, true), 'Arimo Regular Italic');
    expect(fontDisplayName('Foo', 600, false), 'Foo Semi Bold');
    expect(
      fontFileName('googlefonts?name=Lobster&weight=400'),
      'Lobster-400.ttf',
    );
    expect(
      fontFileName('googlefonts?name=Roboto&weight=700&italic=1'),
      'Roboto-700-italic.ttf',
    );
    expect(fontFileName('imported?name=My Font.otf'), 'My Font.otf');
    expect(
      const FontVariant('Lobster', 700, true).id,
      'googlefonts?name=Lobster&weight=700&italic=1',
    );
  });

  testWidgets('reads the bundled catalog', (t) async {
    final c = (await t.runAsync(fontCatalog))!;
    expect(c.length, 884);
    expect(c.first.name, 'Roboto');
    expect(c.first.variants.map((v) => v.code), contains(14));
  });
}
