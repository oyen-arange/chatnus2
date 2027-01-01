import 'package:flutter_test/flutter_test.dart';
import 'package:catslovecut/am_ui.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('the screen opened last picks the window shape', () {
    final home = Object(), editor = Object(), export = Object();
    DeskWindow.want(home, phone: true);
    expect(DeskWindow.shown, isTrue);
    DeskWindow.want(editor, phone: false);
    expect(DeskWindow.shown, isFalse);
    DeskWindow.want(export, phone: true);
    expect(DeskWindow.shown, isTrue);
    DeskWindow.drop(export);
    expect(DeskWindow.shown, isFalse);
    DeskWindow.drop(editor);
    expect(DeskWindow.shown, isTrue);
  });
}
