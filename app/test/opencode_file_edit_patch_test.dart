import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/file_tools/opencode_file_edit.dart';
import 'package:starmd/ai/file_tools/opencode_file_patch.dart';

void main() {
  group('fixed OpenCode edit tiers', () {
    test(
      'exact wins over typography fold, duplicate matches require replaceAll',
      () {
        expect(
          deriveOpenCodeEdit(
            "who's there\nwho’s there",
            "who's",
            'who is',
            replaceAll: true,
          ),
          (text: 'who is there\nwho’s there', matches: 1),
        );
        expect(
          deriveOpenCodeEdit(
            'a “b” ‐ c d',
            'a "b" - c d',
            'changed',
            replaceAll: false,
          ),
          (text: 'changed', matches: 1),
        );
        expect(deriveOpenCodeEdit('a\na\na', 'a', 'b', replaceAll: false), (
          text: 'a\na\na',
          matches: 3,
        ));
        expect(deriveOpenCodeEdit('a\na\na', 'a', 'b', replaceAll: true), (
          text: 'b\nb\nb',
          matches: 3,
        ));
      },
    );

    test('trailing whitespace and mixed endings preserve untouched bytes', () {
      expect(
        deriveOpenCodeEdit(
          'kept\r\nhello  \r\nworld \nlast  \r\nend',
          'hello\nworld\nlast',
          'hello\nother\nlast',
          replaceAll: false,
        ),
        (text: 'kept\r\nhello\r\nother\nlast\r\nend', matches: 1),
      );
      expect(
        deriveOpenCodeEdit(
          'begin\r\none\ntwo\r\nend',
          'one\ntwo',
          'one\nmore\ntwo',
          replaceAll: false,
        ),
        (text: 'begin\r\none\nmore\ntwo\r\nend', matches: 1),
      );
    });

    test('explicit ending changes apply to exact bytes', () {
      expect(
        deriveOpenCodeEdit('x\r\nx\nx\r\n', 'x\r\n', 'x\n', replaceAll: true),
        (text: 'x\nx\nx\n', matches: 2),
      );
    });

    test('invalid operands and miss hints', () {
      expect(
        () => deriveOpenCodeEdit('a', '', 'b', replaceAll: false),
        throwsFormatException,
      );
      expect(
        () => deriveOpenCodeEdit('a', 'a', 'a', replaceAll: false),
        throwsFormatException,
      );
      expect(
        openCodeEditMissHint(
          'private\nThe match\nslightly different\nOther anchor\nnot visible',
          'The  match\nold value\nOther anchor\n',
          'new',
        ),
        'The closest lines in the file:\n2: The match\n3: slightly different\n4: Other anchor',
      );
    });
  });

  group('fixed OpenCode patch syntax and matching', () {
    test('add, update, move and delete, including blank add line', () {
      final items = parseOpenCodePatch('''*** Begin Patch
*** Add File: new.md
+line
+
*** Update File: old.md
*** Move to: moved.md
@@ anchor
-first
+next
*** End of File
*** Delete File: gone.md
*** End Patch''');
      expect(items.map((h) => h.kind), [
        OpenCodePatchKind.add,
        OpenCodePatchKind.update,
        OpenCodePatchKind.delete,
      ]);
      expect(items.first.added, 'line\n\n');
      expect(items[1].moveTo, 'moved.md');
      expect(
        deriveOpenCodePatch('old.md', items[1].chunks, 'anchor\nfirst\n'),
        'anchor\nnext\n',
      );
    });

    test('exact tier wins across range and EOF does not fall back', () {
      final h = parseOpenCodePatch('''*** Begin Patch
*** Update File: v.md
@@
-hit
+edited
*** End Patch''').single;
      expect(
        deriveOpenCodePatch('v.md', h.chunks, 'hit  \nhit\nlast\n'),
        'hit  \nedited\nlast\n',
      );
      h.chunks.single.eof = true;
      expect(
        () => deriveOpenCodePatch('v.md', h.chunks, 'hit\nlast\n'),
        throwsFormatException,
      );
    });

    test('mixed endings and exact bytes of patch context stay intact', () {
      final h = parseOpenCodePatch('''*** Begin Patch
*** Update File: mixed.md
@@
 first
-old
+new
 last
*** End Patch''').single;
      expect(
        deriveOpenCodePatch(
          'mixed.md',
          h.chunks,
          'untouched\nfirst  \r\nold\nlast  \r\n',
        ),
        'untouched\nfirst  \r\nnew\nlast  \r\n',
      );
    });

    test('heredoc wrapper is parsed without executing it', () {
      final items = parseOpenCodePatch('''cat <<'PATCH'
*** Begin Patch
*** Add File: text.md
+contents
*** End Patch
PATCH''');
      expect(items.single.added, 'contents\n');
    });

    test('invalid headers, delete bodies and empty changes rejected', () {
      expect(
        () => parseOpenCodePatch('*** Add File: x\n+line'),
        throwsFormatException,
      );
      expect(
        () => parseOpenCodePatch(
          '*** Begin Patch\n*** Delete File: x\n+line\n*** End Patch',
        ),
        throwsFormatException,
      );
      expect(
        () => parseOpenCodePatch(
          '*** Begin Patch\n*** Update File: x\n@@\n*** End Patch',
        ),
        throwsFormatException,
      );
    });
  });
}
