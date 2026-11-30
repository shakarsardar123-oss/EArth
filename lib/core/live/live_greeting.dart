import 'dart:math';

final Random _greetRng = Random();
int _lastGreetIndex = -1;

String _pickGreeting(List<String> options) {
  var i = _greetRng.nextInt(options.length);
  if (options.length > 1 && i == _lastGreetIndex) {
    i = (i + 1) % options.length;
  }
  _lastGreetIndex = i;
  return options[i];
}

String liveGreeting(DateTime now) {
  final h = now.hour;
  if (h >= 3 && h < 5) {
    return _pickGreeting([
      'بەرەبەیانت باش سەرۆک، فەرموو.',
      'بەرەبەیانت باش گەورەم، چیت بۆ بکەم؟',
      'سەرۆک، ئەم کاتە زوو لێرەم، فەرموو.',
    ]);
  }
  if (h >= 5 && h < 12) {
    return _pickGreeting([
      'بەیانیت باش سەرۆک، فەرموو.',
      'بەیانیت باش گەورەم، لێرەم.',
      'سەرۆک بەیانیت باش، چیت بۆ بکەم؟',
      'فەرموو سەرۆک، ئەمرت چییە؟',
    ]);
  }
  if (h >= 12 && h < 15) {
    return _pickGreeting([
      'نیوەڕۆت باش سەرۆک، فەرموو.',
      'فەرموو سەرۆک، لێرەم.',
      'سەرۆک، چیت دەوێت؟',
    ]);
  }
  if (h >= 15 && h < 17) {
    return _pickGreeting([
      'عەسرت باش سەرۆک، فەرموو.',
      'گەورەم لێرەم، چیت بۆ بکەم؟',
      'سەرۆک، ئەمرت چییە؟',
    ]);
  }
  if (h >= 17 && h < 21) {
    return _pickGreeting([
      'ئێوارەت باش سەرۆک، فەرموو.',
      'سەرۆک لێرەم، چیت دەوێت؟',
      'ئێوارەت باش گەورەم، چیت بۆ بکەم؟',
    ]);
  }
  return _pickGreeting([
    'شەوت باش سەرۆک، فەرموو.',
    'سەرۆک، ئەم کاتە لێرەم، چیت بۆ بکەم؟',
    'فەرموو گەورەم، ئەمر بفەرموو.',
  ]);
}
