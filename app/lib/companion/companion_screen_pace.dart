import 'package:dsh_client/companion.dart' show companionGraphemePrefix, companionScalarText, companionScreenLineWords;
import 'package:flutter/widgets.dart' show StringCharacters;

import '../pets/pet_name_alias.dart' show unicodeNfc;
import 'companion_reply.dart' show companionEmotionName, companionWithoutMarks;

export 'package:dsh_client/companion.dart' show companionScreenLineWords;

/// What each frequency the person picks means, in one place. [glance]: how
/// often she looks (ms); [aside]: how often she may speak up properly (ms);
/// [salience]: the least that is worth that aside; [mindsBusy]: she waits
/// while the person types; [backsOff]: unanswered lines slow her down.
typedef CompanionScreenTempo = ({int glance, int aside, double salience, bool mindsBusy, bool backsOff});

const companionScreenTempos = <String, CompanionScreenTempo>{
  'quiet': (glance: 60000, aside: 180000, salience: .8, mindsBusy: true, backsOff: true),
  'normal': (glance: 20000, aside: 60000, salience: .7, mindsBusy: true, backsOff: false),
  'chatty': (glance: 10000, aside: 30000, salience: .6, mindsBusy: false, backsOff: false),
  'live': (glance: 5000, aside: 12000, salience: .5, mindsBusy: false, backsOff: false),
};

const companionScreenRepeatWindow = 30 * 60 * 1000;

/// Local timing policy for optional screen companionship. It never sends a
/// request, displays a line, or writes a memory. The person's hourly limit,
/// if they set one, is counted by the native observer after an actual line.
class CompanionScreenPace {
  String frequency = 'normal';
  int? _cheapAt;
  int? _seriousAt;
  int? _userAt;
  int _unanswered = 0;
  final List<CompanionDisplayedScreenLine> _recentQuips = [];

  /// Salience at which she speaks up even while the person is busy.
  static const busySalience = .85;

  int get unanswered => _unanswered;

  CompanionScreenTempo get _tempo => companionScreenTempos[frequency] ?? companionScreenTempos['normal']!;

  void userSpoke(int? at) {
    if (at == null || (_userAt != null && at <= _userAt!)) return;
    _userAt = at;
    _unanswered = 0;
  }

  bool _repliedRecently(int now) => _userAt != null && now >= _userAt! && now - _userAt! <= 120000;

  double _factor(int now) {
    // Quiet only: lines nobody answered slow her a quarter each, to twice at most.
    final backoff = _tempo.backsOff ? (1 + (_unanswered - 1) * .25).clamp(1.0, 2.0).toDouble() : 1.0;
    final replied = _repliedRecently(now) ? .8 : 1.0;
    return backoff * replied;
  }

  bool cheapDue(int now) => _cheapAt == null || glanceDueSince(now, _cheapAt!);

  bool glanceDueSince(int now, int since) => now >= since && now - since >= (_tempo.glance * _factor(now)).ceil();

  /// A displayed or deliberately skipped reading starts the next glance wait.
  void cheapStarted(int now) {
    _cheapAt = now;
  }

  bool quipDue(int now, CompanionScreenReading reading, {required bool userBusy}) {
    if (frequency == 'chatty' || frequency == 'live') return true;
    if (reading.salience < _tempo.salience) return false;
    if (_userAt != null && (now < _userAt! || now - _userAt! < 3000)) return false;
    if (waitsForIdle(reading) && (userBusy || reading.busy)) return false;
    return _seriousAt == null || now >= _seriousAt! && now - _seriousAt! >= (_tempo.aside * _factor(now)).ceil();
  }

  bool seriousDue(int now, CompanionScreenReading reading, {required bool userBusy}) {
    if (frequency == 'chatty' || frequency == 'live') return false;
    if (!_repliedRecently(now) && (_hasQuipWords(reading.quip) || reading.salience < busySalience)) return false;
    return quipDue(now, reading, userBusy: userBusy);
  }

  /// Whether her line must find the person idle: only where busy matters.
  bool waitsForIdle(CompanionScreenReading reading) => _tempo.mindsBusy && reading.salience < busySalience;

  bool quipIsNew(String text, {
    int? now,
    bool Function()? earlierRepeats,
    bool Function(List<CompanionDisplayedScreenLine>)? historyRepeats,
  }) {
    if (now != null) _recentQuips.removeWhere((line) => now - line.at > companionScreenRepeatWindow);
    if (!_hasQuipWords(text)) return false;
    if (historyRepeats != null) return !historyRepeats(_recentQuips);
    return !(_repeats(text, _recentQuips.map((line) => line.text)) ?? earlierRepeats?.call() ?? false);
  }

  /// A different history retires only its cached words, keeping the real pace.
  void clearQuips() => _recentQuips.clear();

  /// Only an actual visible presentation creates an unanswered opportunity.
  void shown(int now, CompanionScreenReading reading, {required bool quip, String? text, String? id, int? nextSeq}) {
    _seriousAt = now;
    _unanswered++;
    _recentQuips.removeWhere((line) => now - line.at > companionScreenRepeatWindow);
    final words = text ?? (quip ? reading.quip : null);
    if (words != null) {
      _recentQuips.add((text: words, at: now, id: id, nextSeq: nextSeq));
    }
  }

  static final _quipContent = RegExp(r'[^\s\p{Cc}\p{Default_Ignorable_Code_Point}]', unicode: true);
  static bool _hasQuipWords(String text) => _quipContent.hasMatch(_normalize(text));

  static String _normalize(String text) =>
      text.toLowerCase().replaceAll(RegExp(r'[\s，。！？、；：,.．!?;:“”「」『』（）()【】\[\]—…]+'), '');

  static const _scoreNumerals = '0-9零〇一二两三四五六七八九十百千万亿';
  static final _hanScoreDigit = RegExp('[零一二三四五六七八九]');

  // Standard written scores also occur beside decimal ones in the same history.
  // Require explicit place values to equate them. Ambiguous shorthand stays literal.
  static String _scoreValue(String side) {
    final digits = side
        .replaceAll('〇', '零')
        .replaceAll('两', '二')
        .replaceAllMapped(_hanScoreDigit, (match) => '零一二三四五六七八九'.indexOf(match[0]!).toString());
    final places = _scorePlaces.firstMatch(digits);
    if (places == null) return digits.replaceFirst(_scorePadding, '');
    final thousands = int.tryParse(places[1] ?? '') ?? 0;
    final hundreds = int.tryParse(places[2] ?? '') ?? 0;
    final tens = places[3] == '' ? 1 : int.tryParse(places[3] ?? '') ?? 0;
    final ones = int.tryParse(places[4] ?? '') ?? 0;
    return '${thousands * 1000 + hundreds * 100 + tens * 10 + ones}';
  }

  static final _scorePadding = RegExp(r'^0+(?=[0-9])');
  static final _scorePlaces = RegExp(r'^(?!.*[千百][1-9]$)(?:([1-9])千)?(?:0?([1-9])百)?(?:0?([1-9]?)十)?(?:0?([1-9]))?$');
  static const _scoreSpace = r'[\p{Zs}\t]*';
  // A single Han digit ends a side unless a place marker extends it. In
  // 二比一一度领先 the second 一 starts the next word.
  static const _hanDigit = '零〇一二两三四五六七八九';
  static const _hanSide = '(?:[$_hanDigit十百千万亿]*[十百千万亿](?:[零〇]?[$_hanDigit])?|[$_hanDigit])';
  static const _scoreStart = '(?<![$_scoreNumerals])([$_scoreNumerals]+)$_scoreSpace比$_scoreSpace';
  static final _number = RegExp(
    '$_scoreStart([0-9]+|$_hanSide)|'
    r'[-−]?(?:[0-9]+(?:[.,:][0-9]+)*|(?<![.．])\.[0-9]+)',
    unicode: true,
  );

  // 二十分 can be twenty points or two followed by the word 十分. Only
  // split the score when the other clause identifies the same predicate.
  static const _beforeAdverb = r'(?=十分(?!钟|制|之|出(?:胜负|高下|输赢))\p{Script=Han})';
  static final _scoreBoundary = RegExp('$_scoreStart([0-9]+|$_hanSide$_beforeAdverb|$_hanSide)|[0-9]+:[0-9]+', unicode: true);
  static final _followingDegree = RegExp(
    '$_scoreSpace[，,]?$_scoreSpace(?:十分|很|非常|特别|格外|相当|尤为|极其|极为|颇为|分外|更加|挺)',
    unicode: true,
  );

  static final _clauseBreak = RegExp(r'[，。！？；!?;\n]|[.,](?![0-9])');

  static ({String text, bool sameWording}) _separateScoreWords(String text, String other) {
    if (!text.contains('十分')) return (text: text, sameWording: true);
    String subject(String line, int at) => _words(line.substring(0, at).split(_clauseBreak).last);
    String predicate(String line, int at) => line.substring(at).split(_clauseBreak).first.trim();
    final peers = _scoreBoundary.allMatches(other).iterator;
    var sameWording = true;
    final separated = text.replaceAllMapped(_scoreBoundary, (match) {
      final score = match[0]!;
      if (!peers.moveNext() || match[1] == null || !text.startsWith('十分', match.end)) return score;
      final peer = peers.current;
      if (subject(text, match.start) != subject(other, peer.start)) return score;
      final peerScore = _number.matchAsPrefix(other, peer.start)!;
      final degree = _followingDegree.matchAsPrefix(other, peerScore.end);
      if (degree == null) return score;
      if (predicate(text, match.end + 2) != predicate(other, degree.end)) return score;

      // Both clauses describe the same team and predicate. If the shorter
      // score agrees, 十分 is the degree word in front of that predicate.
      final peerValue = _numbers(peerScore[0]!);
      if (_numbers(score) == peerValue) return '$score ';
      // A full score can leave 分胶着, which cannot stand for 很胶着
      // just because the lines share a long introduction or trailing clause.
      sameWording = false;
      return score;
    });
    return (text: separated, sameWording: sameWording);
  }

  // Only a score label licenses dropping display padding or separator spaces.
  // A clock or duration with the same printed digits keeps its existing meaning.
  static final _labeledScore = RegExp(
    '((?:比分|[记计]分牌)(?:仍然|依然|目前|现在|已经|还是|仍|还)?(?:显示|写着|上是|上|为|是)?$_scoreSpace[:：]?$_scoreSpace)'
    '([0-9]+)$_scoreSpace[:：]$_scoreSpace([0-9]+)(?![0-9:.：])',
    unicode: true,
  );
  // Colon numbers need a time-of-day cue; generic prefixes alone can also
  // introduce scores, but may lead into one (已经凌晨1:10).
  // Point-form hours keep their existing bounded wording and sentence ending.
  // Only 时钟显示 also counts mid-clause; 剩余时间是1:10 is a countdown.
  static final _clockTime = RegExp(
    r'(^|[，。！？；,.!?;\n]|(?=\s*时钟显示))(?:'
    r'(\s*(?:(?:现在|已经|都|到了)\s*)*(?:现在|已经|都|到了|凌晨|早上|上午|中午|下午|傍晚|晚上|夜里|深夜)\s*)'
    r'(?:[01]?[0-9]|2[0-3]|[零〇一二两三四五六七八九]|十[一二三四五六七八九]?|二十[一二三]?)点'
    r'(?:[0-5]?[0-9]分|[0-5][0-9]|(?:[零〇]|[零〇]?[一二两三四五六七八九]|十[一二三四五六七八九]?'
    r'|[二三四五]十[一二三四五六七八九]?)分|钟|半|一刻|三刻)?'
    r'|(\s*(?:(?:现在|已经|都|到了)\s*)*(?:时间(?:已经|是)|(?:凌晨|早上|上午|中午|下午|傍晚|晚上|夜里|深夜|时钟显示)\s*[:：]?)\s*)'
    r'(?:[01]?[0-9]|2[0-3])[:：][0-5][0-9](?:[:：][0-5][0-9])?)'
    r'(?=\s*(?:$|[，。！？；!?;”」』）)\]]|[.,](?![0-9])|了|还|该|就|才|也|呢))',
  );

  // A bare 时间是 after a lap, result or running countdown can introduce its
  // duration. A timer counts only when it ends the clause (右上角的计时器，
  // 倒计时还在走，) and nothing earlier in it says there is none (没有一个计时器):
  // 没结束的 negates the end of the timer. An absent timer or a nearby clock still leaves the time a clock.
  static final _durationContext = RegExp(
    r'(?:(?:(?:^|[，。！？；,.!?;\n])\s*用时|(?:的|总|净|实际|累计|预计|本次|这次)用时|耗时|成绩(?!单)|'
    r'圈速|单圈|本圈|[这那上下]一?圈|一圈)(?:[^，。！？；,.!?;\n]|(?<=[0-9])[.,](?=[0-9]))*'
    r'|(?:(?<![没无][^，。！？；,.!?;\n]*)|(?:^|[，。！？；,.!?;\n])\s*(?:还|尚)?没(?:有)?(?:结束|停止)的)'
    r'(?:倒计时|计时器)(?:还在走|在走|还在跑|在跑)?)[，,]$',
  );

  // A standalone label can also identify the immediately preceding time.
  static final _lapResultLabel = RegExp(
    r'[\p{Zs}\t]*[，,][\p{Zs}\t]*(?:这是)?本圈的?成绩[\p{Zs}\t]*(?:$|[。.!！])',
    unicode: true,
  );

  // Normalize the digits before checking adjacent signs and separators.
  // A Chinese comma still separates observations, including adjacent counts.
  static final _nonAsciiDigit = RegExp(r'\p{Nd}(?<![0-9])', unicode: true);
  static final _numberChar = RegExp(r'[＋－](?=[.．٫]?[0-9])|[．：٫](?=[0-9])|(?<=[0-9])٬(?=[0-9])');

  // Punctuation after a time label leaves the existing clock and lap cues intact.
  static final _clockLabelSeparator = RegExp(
    r'(?<=时间是|时间已经)[\p{Zs}\t]*[:：][\p{Zs}\t]*(?=[0-9])', unicode: true,
  );

  static String _withoutClockTimes(String text) {
    final digits = text.replaceAllMapped(_nonAsciiDigit, (match) {
      final code = match[0]!.runes.single;
      var first = code;
      // Unicode decimal digits run from zero to nine. Adjacent sets can share a range.
      while (_nonAsciiDigit.hasMatch(String.fromCharCode(first - 1))) {
        first--;
      }
      return ((code - first) % 10).toString();
    });
    final narrow = digits.replaceAllMapped(
      _numberChar,
      (match) => switch (match[0]!) {
        '٫' => '.',
        '٬' => ',',
        final fullwidth => String.fromCharCode(fullwidth.codeUnitAt(0) - 0xfee0),
      },
    ).replaceAll(_clockLabelSeparator, '');
    final withoutClocks = narrow.replaceAllMapped(_clockTime, (match) {
      if (match[3]?.trim() == '时间是') {
        final before = narrow.substring(0, match.start + match[1]!.length);
        if (_durationContext.hasMatch(before) || _lapResultLabel.matchAsPrefix(narrow, match.end) != null) {
          return match[0]!;
        }
      }
      return '${match[1]}${match[2] ?? match[3]}时刻';
    });
    return withoutClocks.replaceAllMapped(_labeledScore, (match) =>
        '${match[1]}${match[2]!.replaceFirst(_scorePadding, '')}:${match[3]!.replaceFirst(_scorePadding, '')}');
  }

  /// The words of [text] with every number as one mark, so 18 and 1.8 read alike here.
  static String _words(String text) => _normalize(unicodeNfc(text.replaceAll(_number, '#')));

  static String _numbers(String text) => _number
      .allMatches(text)
      .map((match) {
        if (match[1] case final left?) return '${_scoreValue(left)}:${_scoreValue(match[2]!)}';
        return match[0]!;
      })
      .join(' ')
      .replaceAll('−', '-');

  // A direct label or clickability claim can change by a single character.
  // Compare only claims about the same control and the same property.
  static const _controlReference =
      r'(?:(?:页面|屏幕|标题|列表|窗口|这个|那个|左|右|上|下|该)[\p{Script=Han}0-9、]{0,24}|保存|发送)?';
  static final _labelState = RegExp(
    '^($_controlReference(?:按钮|状态标签))(?:上)?(?:写着|显示(?:为)?)'
    r'\s*(“|「|『|")(已经|已|尚未|未)([\p{Script=Han}]+)(”|」|』|")$',
    unicode: true,
  );
  static final _buttonState = RegExp(
    '^($_controlReference按钮)(?:现在|目前|已经|终于)?'
    r'(不?)(?:可以|能)点(?:击)?(?:了)?(?:呀|啊)?$',
    unicode: true,
  );
  static const _closingQuote = {'“': '”', '‘': '’', '「': '」', '『': '』', '"': '"', "'": "'"};
  static const _quoteStart = """[“‘「『"]|(?<![A-Za-z0-9])'""";
  static final _openingControlQuote = RegExp(_quoteStart);
  // A confirmation tag belongs to its claim. Keep decimal points and apostrophes inside words.
  static final _controlPunctuation = RegExp(
    r"""\\["'\\]|"""
    """$_quoteStart|[”’」』]|'(?![A-Za-z0-9])|"""
    r"""[，,]\s*(?:(?:对|是)(?:吗|吧)|是不是|对不对|还是[^“”‘’「」『』"'，,。！？!?；;\n]*)\s*[？?]|"""
    r'[，,。！？!?；;\n]|\.(?![0-9])',
  );
  static final _reportedControl = RegExp(
    '(?:说(?!明)|问)(?:道|过)?(?:[：:]?\$|(?=(?!按钮|状态标签)$_controlReference(?:按钮|状态标签)))'
    r'|(?:据说|听说|提示说|通知说)(?=按钮|状态标签)',
    unicode: true,
  );
  static final _conditionalControl = RegExp(
    r'假[设如若定使]|如[果若]|倘[若使]|一旦|万一|即[使便]|除非|(?<![主需重次首紧])要是'
    r'|^只要|只要(?!\s*(?:[￥¥$€£0-9零〇一二两三四五六七八九十百千万亿几半]|不到|大约))'
    r'|举(?:例|(?:一?个)?例子)|[例比譬]如|打(?:一?个)?比方|比方说|(?:以|拿).+为例'
    r'|^在.+情况下$|^当.+(?:时|时候)$',
  );
  static final _spokenOrWrittenWords = RegExp(r'(?:说|写|讲|听|读|录|留下|记下|引用)(?:过|下|出|来|完)?的话$');
  // Bare 若 can introduce a condition with any subject. A quantity, idiom or
  // a short name followed by a report of the person's activity is different.
  static final _factualRuoLead = RegExp(
    r'^若(?:干|.若.|无其事|有所思|无旁人)|^若(?![我你您他她它])[\p{Script=Han}]'
    r'(?:(?:今天|今日|刚才|正在|目前|现在).+|(?:已经|已|刚)?(?:上线|在线|演示|签到|到场|发言|回复|出席|报到)(?:了|过|着)?)$',
    unicode: true,
  );

  static bool _isConditionalControl(String clause) => _conditionalControl.hasMatch(clause) ||
      (clause.endsWith('的话') && !_spokenOrWrittenWords.hasMatch(clause)) ||
      (clause.startsWith('若') && !_factualRuoLead.hasMatch(clause));

  static Iterable<(String, String, String)> _controlClauses(String text) sync* {
    final quotes = <String>[];
    final unquoted = StringBuffer();
    var start = 0, visibleFrom = 0;
    for (final mark in _controlPunctuation.allMatches(text)) {
      final symbol = mark[0]!;
      if (symbol.startsWith(r'\')) continue;
      if (quotes.isNotEmpty && quotes.last == symbol) {
        quotes.removeLast();
        if (quotes.isEmpty) visibleFrom = mark.end;
      } else if (_closingQuote[symbol] case final close?) {
        if (symbol != "'" || _openingControlQuote.matchAsPrefix(text, mark.start) != null) {
          if (quotes.isEmpty) {
            unquoted.write(text.substring(visibleFrom, mark.start));
            unquoted.write(' ');
          }
          quotes.add(close);
        }
      } else if (quotes.isEmpty && !_closingQuote.containsValue(symbol)) {
        unquoted.write(text.substring(visibleFrom, mark.start));
        yield (text.substring(start, mark.start).trim(), symbol, unquoted.toString().trim());
        unquoted.clear();
        start = visibleFrom = mark.end;
      }
    }
    if (start < text.length) {
      if (quotes.isEmpty) unquoted.write(text.substring(visibleFrom));
      yield (text.substring(start).trim(), '', unquoted.toString().trim());
    }
  }

  static ({Map<(String, String?), bool?> states, String wording}) _controlStates(String text) {
    if (!text.contains('按钮') && !text.contains('状态标签')) return (states: const {}, wording: text);
    final states = <(String, String?), bool?>{};
    final wording = <String>[];
    var reported = false, conditional = false;
    for (final (clause, end, unquoted) in _controlClauses(text)) {
      final quoteStart = clause.indexOf(_openingControlQuote);
      final lead = quoteStart < 0 ? clause : clause.substring(0, quoteStart);
      reported |= _reportedControl.hasMatch(lead);
      conditional |= _isConditionalControl(unquoted);
      final indirect = reported || conditional;
      final comma = end == '，' || end == ',';
      // A closed quotation ends reported speech, while a quoted value can be part of a condition.
      reported = reported && comma && quoteStart < 0;
      conditional = conditional && comma;
      if (indirect || end.endsWith('？') || end.endsWith('?')) {
        wording.add(clause);
        continue;
      }
      final label = _labelState.firstMatch(clause);
      final (String, String?) key;
      final bool positive;
      if (label != null && _closingQuote[label[2]] == label[5]) {
        key = (label[1]!, label[4]!);
        positive = label[3]!.startsWith('已');
      } else {
        final button = _buttonState.firstMatch(clause);
        if (button == null) {
          wording.add(clause);
          continue;
        }
        key = (button[1]!, null);
        positive = button[2]!.isEmpty;
      }
      wording.add(key.$2 == null ? '${key.$1}可以点击' : '${key.$1}写着${key.$2}');
      // Conflicting statements about this control do not establish its state.
      states.update(key, (old) => old == positive ? positive : null, ifAbsent: () => positive);
    }
    return (states: states, wording: wording.join('，'));
  }

  static bool _alike(String left, String right) {
    if (left == right) return true;
    Set<String> pairs(String text) {
      final chars = text.runes.toList();
      return {
        for (var i = 0; i + 1 < chars.length; i++) String.fromCharCodes([chars[i], chars[i + 1]]),
      };
    }

    final a = pairs(left), b = pairs(right);
    return a.isNotEmpty && b.isNotEmpty && 2 * a.intersection(b).length / (a.length + b.length) >= .8;
  }

  /// Whether [line] is nearly the same words as [earlier] (oldest first). The
  /// newest such line decides: its numbers again say nothing new, a changed one
  /// is news (18 failing, then 1, then 18 again; 1.8% then 18%). A clock ticking
  /// forward is still the same observation, not that kind of progress. Null
  /// means no related line here, so the caller may consult earlier history.
  static bool? _repeats(String line, Iterable<String> earlier) {
    if (!_hasQuipWords(line)) return null;
    final current = _withoutClockTimes(line);
    final words = _words(current);
    final controls = _controlStates(current);
    for (final old in earlier.toList().reversed) {
      if (!_hasQuipWords(old)) continue;
      final previous = _withoutClockTimes(old);
      final oldScore = _separateScoreWords(previous, current);
      final newScore = _separateScoreWords(current, previous);
      var alike = _alike(_words(oldScore.text), newScore.text == current ? words : _words(newScore.text));
      if (controls.states.isNotEmpty) {
        final past = _controlStates(oldScore.text);
        final opposite = past.states.entries.any((state) {
          final now = controls.states[state.key];
          return now != null && state.value != null && now != state.value;
        });
        // A short label may have too few matching bigrams after changing one
        // character. The shared control and predicate identify its last state.
        if (opposite) {
          if (alike || _alike(_words(past.wording), _words(controls.wording))) return false;
        } else if (!alike && past.states.length == controls.states.length) {
          // For a short equivalent label, require every control state and all
          // surrounding words to match. Numeric changes still count below.
          alike = past.states.entries.every((state) => state.value != null && controls.states[state.key] == state.value)
              && _words(past.wording) == _words(controls.wording);
        }
      }
      if (alike) {
        return oldScore.sameWording && newScore.sameWording && _numbers(oldScore.text) == _numbers(newScore.text);
      }
    }
    return null;
  }
}

/// A line she said about the screen, kept in the conversation on this phone,
/// and when she said it (ms on the caller's clock).
typedef CompanionScreenLine = ({String text, int at});

/// A local display can precede its durable receipt or survive a failed write.
typedef CompanionDisplayedScreenLine = ({String text, int at, String? id, int? nextSeq});

/// [stored] is in original archive sequence order. Interleave each local display
/// at the archive frontier it actually observed. A delayed save of the same id
/// is a receipt for that display, not another time that the person saw it.
bool companionOrderedScreenLineRepeats(
  String text,
  List<CompanionDisplayedScreenLine> displayed,
  Iterable<({String id, String text, int seq})> stored,
) {
  final localIds = {for (final line in displayed) ?line.id};
  final rows = stored.where((row) => !localIds.contains(row.id)).iterator;
  Iterable<String> words() sync* {
    var available = rows.moveNext();
    for (final line in displayed) {
      final next = line.nextSeq;
      while (available && (next == null || rows.current.seq < next)) {
        yield rows.current.text;
        available = rows.moveNext();
      }
      yield line.text;
    }
    while (available) {
      yield rows.current.text;
      available = rows.moveNext();
    }
  }
  return CompanionScreenPace._repeats(text, words()) ?? false;
}

/// Whether [line] says again, in nearly the same words, what she said lately.
/// The same thing in other words is the model's call: it is shown [earlier].
bool companionScreenLineRepeats(String line, Iterable<CompanionScreenLine> earlier) =>
    CompanionScreenPace._repeats(line, earlier.map((old) => old.text)) ?? false;

/// [lines] for her model: what she said and how many minutes ago.
List<Map<String, Object?>> companionScreenLinesInput(List<CompanionScreenLine> lines, {required int now}) => [
  for (final line in lines) {'text': line.text, 'minutes_ago': now > line.at ? (now - line.at) ~/ 60000 : 0},
];

/// [lines] as her aside is told them: 「…」（N 分钟前） each.
String companionScreenLinesSaid(List<CompanionScreenLine> lines, {required int now}) =>
    [for (final line in companionScreenLinesInput(lines, now: now)) '「${line['text']}」（${line['minutes_ago']} 分钟前）']
        .join();

/// Model detail is a small piece of screen data, never another spoken line.
String companionScreenSaw(Object? value) {
  if (value is! String || !companionScalarText(value, controls: true)) return '';
  var words = value;
  for (;;) {
    final clean = companionWithoutMarks(words.replaceAll(RegExp(r'[\x00-\x1f\x7f-\x9f\s]+'), ' '));
    if (clean == words) break;
    words = clean;
  }
  return companionGraphemePrefix(words, 20).trim();
}

final _quipSentenceEnd = RegExp(r'[。！？!?]|\.(?=\s|$)');

String _screenQuip(String raw) {
  final words = companionScreenLineWords(raw);
  var used = 0;
  var end = 0;
  var beforeEllipsis = 0;
  var sentenceEnd = 0;
  for (final glyph in words.characters) {
    used += glyph.runes.length;
    if (used > 45) break;
    final start = end;
    end += glyph.length;
    if (used < 45) beforeEllipsis = end;
    if (_quipSentenceEnd.matchAsPrefix(words, start) != null) sentenceEnd = end;
  }
  if (end == words.length) return words;
  if (sentenceEnd > 0) return words.substring(0, sentenceEnd).trimRight();
  return '${words.substring(0, beforeEllipsis)}…';
}

class CompanionScreenReading {
  const CompanionScreenReading({
    required this.scene,
    required this.mood,
    required this.salience,
    required this.busy,
    required this.quip,
    required this.emotion,
    this.saw = '',
  });
  final String scene;
  final String mood;
  final double salience;
  final bool busy;
  final String quip;
  final String emotion;
  final String saw;

  static const _fields = {'scene', 'mood', 'salience', 'busy', 'quip', 'emotion'};

  /// A wrong field keeps the rest; an object with none of them is no reading.
  static CompanionScreenReading? parse(Map<String, Object?>? value) {
    if (value == null || !value.keys.any(_fields.contains)) return null;
    String text(String key, [String fallback = '']) => switch (value[key]) {
      final String word => word.trim(),
      _ => fallback,
    };
    final scene = text('scene').toLowerCase();
    final salience = switch (value['salience']) {
      final num number => number.toDouble(),
      final String number => double.tryParse(number.trim()) ?? 0.0,
      _ => 0.0,
    };
    final quip = text('quip');
    const scenes = {'gaming', 'coding', 'video', 'reading', 'chatting', 'idle', 'other'};
    return CompanionScreenReading(
      scene: scenes.contains(scene) ? scene : 'other',
      mood: String.fromCharCodes(text('mood', 'calm').runes.take(40)),
      salience: salience.isFinite ? salience.clamp(0.0, 1.0).toDouble() : 0.0,
      busy: value['busy'] == true || text('busy').toLowerCase() == 'true',
      quip: _screenQuip(quip),
      saw: companionScreenSaw(value['saw']),
      emotion: companionEmotionName(text('emotion')) ?? 'calm',
    );
  }
}
