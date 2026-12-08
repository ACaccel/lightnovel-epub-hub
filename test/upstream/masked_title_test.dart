import 'package:lightnovel_epub_hub/upstream/adapter.dart';
import 'package:test/test.dart';

void main() {
  test('restores letters the chapter page masks with 〇', () {
    expect(restoreMaskedTitle('狼与灰S笑脸', '狼与灰〇笑脸'), '狼与灰色笑脸');
    expect(
      restoreMaskedTitle(
        '第一话「Q操教育之国」 - Do What We Say！-',
        '第一话「〇操教育之国」 - Do What We Say！-',
      ),
      '第一话「情操教育之国」 - Do What We Say！-',
    );
  });

  test('keeps real letters and unknown or misaligned masks', () {
    expect(restoreMaskedTitle('第三话「N之国」─N─', '第三话「N之国」─N─'), '第三话「N之国」─N─');
    expect(restoreMaskedTitle('梦魔的YH', '梦魔的〇〇'), '梦魔的YH');
    expect(restoreMaskedTitle('灰S', '灰色的'), '灰S');
  });

  test('only names with a letter next to Chinese text are checked', () {
    expect(mayBeMaskedTitle('狼与灰S笑脸'), isTrue);
    expect(mayBeMaskedTitle('Q人节短篇'), isTrue);
    expect(mayBeMaskedTitle('Prologue 黑色英雄'), isFalse);
    expect(mayBeMaskedTitle('第三章 精灵战争〈Date of Spirit〉'), isFalse);
  });

  test('reads the chapter heading', () {
    expect(
      parseBiliPageTitle(
        '<div class="atitle"><h1 id="atitle">狼与灰〇笑脸</h1><h3>卷</h3></div>',
      ),
      '狼与灰〇笑脸',
    );
  });
}
