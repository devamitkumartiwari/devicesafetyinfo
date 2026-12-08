import 'dart:math';

import 'package:device_safety_info/env.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, String> values(String text, {bool strict = true}) =>
    Env.fromString(text, strict: strict).toMap();

List<EnvIssue> issuesOf(String text, {bool strict = true}) =>
    const EnvParser().parse(text, strict: strict).issues;

void main() {
  group('basics', () {
    test('key=value pairs, blank lines and full-line comments', () {
      expect(values('# header\n\nA=1\n  B = two  \n#C=3\n'), {
        'A': '1',
        'B': 'two',
      });
    });

    test('export prefix needs whitespace after it', () {
      expect(values('export A=1\nexportX=2\nexport=3'), {
        'A': '1',
        'exportX': '2',
        'export': '3',
      });
    });

    test('keys may contain digits, _ and .', () {
      expect(values('_A1.b_2=x'), {'_A1.b_2': 'x'});
    });

    test('value may contain "="', () {
      expect(values('Q=a=b=c'), {'Q': 'a=b=c'});
    });

    test('empty values', () {
      expect(values('A=\nB=""\nC=\'\'\nD= # comment'), {
        'A': '',
        'B': '',
        'C': '',
        'D': '',
      });
    });

    test('BOM and CRLF / CR line endings', () {
      expect(values('\uFEFFA=1\r\nB=2\rC=3'), {'A': '1', 'B': '2', 'C': '3'});
    });

    test('unicode keys values and emoji survive', () {
      expect(values('GREETING="नमस्ते 👋"'), {'GREETING': 'नमस्ते 👋'});
    });
  });

  group('comments', () {
    test('# needs whitespace before it to start an inline comment', () {
      expect(values('COLOR=#ff0000\nA=abc#def\nB=abc #def\nC=abc\t# def'), {
        'COLOR': '#ff0000',
        'A': 'abc#def',
        'B': 'abc',
        'C': 'abc',
      });
    });

    test('comments after a closing quote', () {
      expect(values('A="x # y" # real comment'), {'A': 'x # y'});
    });
  });

  group('quotes', () {
    test('single and backtick quotes are literal', () {
      expect(
        values(
          r"A='$HOME \n'"
          '\nB=`\$X \\t`',
        ),
        {'A': r'$HOME \n', 'B': r'$X \t'},
      );
    });

    test('double quotes support escapes', () {
      expect(values(r'A="l1\nl2\t\"q\" \\ \$ \u00e9 \u{1F600}"'), {
        'A': 'l1\nl2\t"q" \\ \$ é 😀',
      });
    });

    test('quoted values may span lines', () {
      expect(values('KEY="-----BEGIN-----\nabc\n-----END-----"\nNEXT=1'), {
        'KEY': '-----BEGIN-----\nabc\n-----END-----',
        'NEXT': '1',
      });
      expect(values("S='a\nb'"), {'S': 'a\nb'});
    });

    test('a single quote inside double quotes and vice versa', () {
      expect(values('A="it\'s"\nB=\'say "hi"\''), {
        'A': "it's",
        'B': 'say "hi"',
      });
    });

    test('quotes keep surrounding whitespace', () {
      expect(values('A="  padded  "'), {'A': '  padded  '});
    });

    test('unknown escapes are kept and warned about', () {
      final issues = issuesOf(r'A="\q"');
      expect(issues.single.severity, EnvIssueSeverity.warning);
      expect(values(r'A="\q"'), {'A': r'\q'});
    });

    test('unquoted backslashes are kept except before \$', () {
      expect(
        values(
          r'P=C:\dir\file'
          '\nD=cost \\\$5',
        ),
        {'P': r'C:\dir\file', 'D': r'cost $5'},
      );
    });
  });

  group('interpolation', () {
    test(r'$VAR and ${VAR}', () {
      expect(
        values('HOST=api.example.com\nURL=https://\${HOST}/v1\nU2=\$HOST'),
        {
          'HOST': 'api.example.com',
          'URL': 'https://api.example.com/v1',
          'U2': 'api.example.com',
        },
      );
    });

    test('forward references resolve', () {
      expect(values('URL=https://\$HOST\nHOST=h'), {
        'URL': 'https://h',
        'HOST': 'h',
      });
    });

    test(r'${VAR:-default} for unset or empty', () {
      expect(values('E=\nA=\${E:-x}\nB=\${NOPE:-y}\nC=\${A:-z}'), {
        'E': '',
        'A': 'x',
        'B': 'y',
        'C': 'x',
      });
    });

    test('defaults may contain references', () {
      expect(values('H=h\nA=\${NOPE:-\${H}:80}'), {'H': 'h', 'A': 'h:80'});
    });

    test('no interpolation in single quotes; works in double quotes', () {
      expect(values('H=h\nA=\'\$H\'\nB="\$H!"'), {
        'H': 'h',
        'A': r'$H',
        'B': 'h!',
      });
    });

    test(r'a lone $ is literal', () {
      expect(values(r'A=$5 and $ and x'), {'A': r'$5 and $ and x'});
    });

    test(r'${VAR:?message} fails with the message', () {
      final e = _parseError('A=\${TOKEN:?set TOKEN in CI}');
      expect(
        e.issues.single.message,
        contains('TOKEN is required by A: set TOKEN in CI'),
      );
    });

    test(
      'undefined reference: error in strict, warning + empty in lenient',
      () {
        final e = _parseError('A=\$NOPE');
        expect(e.issues.single.message, contains('references NOPE'));
        final env = Env.fromString('A=x\$NOPE', strict: false);
        expect(env.string('A'), 'x');
        expect(env.issues.single.severity, EnvIssueSeverity.warning);
      },
    );

    test('cycles are reported once, not followed', () {
      final e = _parseError('A=\$B\nB=\$C\nC=\$A');
      expect(
        e.issues.where((i) => i.message.contains('Circular')),
        hasLength(1),
      );
      expect(e.issues.first.message, contains('->'));
    });

    test('self reference is a cycle', () {
      expect(_parseError('A=x\$A').issues.single.message, contains('A -> A'));
    });
  });

  group('errors with positions and recovery', () {
    test('every bad line is reported with line and column', () {
      final issues = issuesOf('A=1\n1BAD=2\nNOEQUALS\nC="open\nD=4');
      final errors = issues.where((i) => i.isError).toList();
      expect(errors.map((i) => i.line), [2, 3, 4]);
      expect(errors[0].message, contains('Expected a key name'));
      expect(errors[1].message, contains('Expected "=" after NOEQUALS'));
      expect(errors[2].message, contains('never closed'));
      expect(errors[2].column, 3);
    });

    test('an unterminated quote does not swallow later lines (lenient)', () {
      final env = Env.fromString('A="open\nB=2\nC=3', strict: false);
      expect(env.toMap(), {'B': '2', 'C': '3'});
    });

    test('text after a closing quote is an error', () {
      expect(
        issuesOf('A="x" y').single.message,
        contains('after the closing quote'),
      );
    });

    test('unclosed \${ is an error', () {
      expect(issuesOf('A=\${HOST').single.message, contains('not closed'));
      expect(
        issuesOf(r'A=${1}').single.message,
        contains('Expected a key name'),
      );
    });

    test('invalid unicode escape', () {
      expect(issuesOf(r'A="\uZZZZ"').single.message, contains('unicode'));
    });

    test('duplicate keys: error in strict, last-wins warning in lenient', () {
      expect(issuesOf('A=1\nA=2').single.isError, isTrue);
      expect(
        issuesOf('A=1\nA=2').single.message,
        contains('first defined on line 1'),
      );
      final env = Env.fromString('A=1\nA=2', strict: false);
      expect(env.string('A'), '2');
      expect(env.issues.single.severity, EnvIssueSeverity.warning);
    });

    test('size limits', () {
      expect(
        const EnvParser(maxLength: 10)
            .parse('A=12345678901')
            .issues
            .single
            .message,
        contains('larger than'),
      );
      expect(
        const EnvParser(maxValueLength: 3)
            .parse('A=1234')
            .issues
            .single
            .message,
        contains('longer than'),
      );
    });

    test('a strict load throws one exception listing every error', () {
      final e = _parseError('1=1\n2=2');
      expect(e.issues.where((i) => i.isError), hasLength(2));
      expect(e.toString(), contains('<string>:1:1'));
      expect(e.toString(), contains('<string>:2:1'));
    });

    test('messages never contain the value', () {
      final e = _parseError('SECRET="sup3r-s3cret\nX=1');
      expect(e.toString(), isNot(contains('sup3r')));
    });
  });

  group('fuzzing', () {
    test('random input never crashes, only reports issues', () {
      final random = Random(42);
      const alphabet = 'AB_=\$\${}:-?#"\'`\\ \t\n\r.xu01{}';
      for (var round = 0; round < 3000; round++) {
        final text = String.fromCharCodes([
          for (var i = 0; i < random.nextInt(60); i++)
            random.nextInt(10) == 0
                ? random.nextInt(0xFFFF)
                : alphabet.codeUnitAt(random.nextInt(alphabet.length)),
        ]);
        try {
          Env.fromString(text, strict: false);
          Env.fromString(text, strict: true);
        } on EnvParseException {
          // expected for bad input
        }
      }
    });

    test('round trip: quoted values parse back to themselves', () {
      final random = Random(7);
      for (var round = 0; round < 500; round++) {
        final value = String.fromCharCodes([
          for (var i = 0; i < random.nextInt(30); i++)
            0x20 + random.nextInt(0x5E),
          if (random.nextBool()) 0x0A,
        ]);
        final escaped = value
            .replaceAll(r'\', r'\\')
            .replaceAll('"', r'\"')
            .replaceAll(r'$', r'\$');
        expect(values('V="$escaped"')['V'], value, reason: 'input: $value');
      }
    });
  });
}

EnvParseException _parseError(String text) {
  try {
    Env.fromString(text, strict: true);
  } on EnvParseException catch (e) {
    return e;
  }
  fail('expected an EnvParseException');
}
