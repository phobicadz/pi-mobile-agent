import 'package:flutter_test/flutter_test.dart';
import 'package:pi_mobile_agent/models/pi_models.dart';
import 'package:pi_mobile_agent/utils/session_edits.dart';

PiTool edit(String path, String before, String after,
        {String? result = 'ok', bool isError = false}) =>
    PiTool(
      name: 'edit',
      arguments: {
        'path': path,
        'edits': [
          {'oldText': before, 'newText': after},
        ],
      },
      result: result,
      isError: isError,
    );

PiTool write(String path, String content) => PiTool(
    name: 'write', arguments: {'path': path, 'content': content}, result: 'ok');

void main() {
  test('edits to one file are one entry, in the order files were touched', () {
    final edits = editsOf([
      edit('b.dart', 'one', 'two'),
      edit('a.dart', 'one', 'two'),
      edit('b.dart', 'three', 'four'),
    ]);
    expect(edits.map((e) => e.path), ['b.dart', 'a.dart']);
    expect(edits.first.hunks, hasLength(2));
  });

  test('one file is one entry however its path was spelled', () {
    final edits = editsOf([
      edit('lib/a.dart', '1', '2'),
      edit('/repo/lib/a.dart', '2', '3'),
      edit('./lib/a.dart', '3', '4'),
    ], cwd: '/repo');
    expect(edits, hasLength(1));
    expect(
        editsOf([
          edit(r'C:\repo\lib\a.dart', '1', '2'),
          edit('lib/a.dart', '2', '3')
        ], cwd: r'C:\repo'),
        hasLength(1));
  });

  test('a directory whose name starts the same is not the working directory',
      () {
    expect(relativeTo('/repo', '/repo-old/a.dart'), '/repo-old/a.dart');
  });

  test('only calls that finished and worked count', () {
    expect(
      editsOf([
        edit('running.dart', 'a', 'b', result: null),
        edit('refused.dart', 'a', 'b', result: 'Error: Could not find oldText'),
        edit('flagged.dart', 'a', 'b', isError: true),
        PiTool(name: 'read', arguments: {'path': 'read.dart'}, result: 'text'),
        PiTool(name: 'bash', arguments: {'command': 'x > y'}, result: ''),
      ]),
      isEmpty,
    );
  });

  test('counts are lines changed, not lines quoted', () {
    final hunk = EditHunk(
      removed: 'keep 1\nold\nkeep 2\nkeep 3\nold too\nkeep 4',
      added: 'keep 1\nnew\nkeep 2\nkeep 3\nnew too\nand more\nkeep 4',
    );
    expect(hunk.counts, (added: 3, removed: 2));
    expect(EditHunk(added: 'a\nb\n').counts, (added: 2, removed: 0),
        reason: 'the last newline ends a line, it does not start one');
    expect(EditHunk(removed: 'a').counts, (added: 0, removed: 1));
  });

  test('a write replaces what was known about the file before it', () {
    final file =
        editsOf([edit('a.dart', '1', '2'), write('a.dart', 'x\ny')]).single;
    expect(file.whole, isTrue);
    expect(file.hunks, hasLength(1));
    expect((file.added, file.removed), (2, 0));
  });

  test('a patch is read file by file', () {
    final edits = editsOf([
      PiTool(
        name: 'apply_patch',
        arguments: {
          'patch': '*** Begin Patch\n'
              '*** Update File: lib/a.dart\n'
              '@@\n context\n-old\n+new\n'
              '@@\n-gone\n'
              '*** Add File: lib/b.dart\n'
              '+first\n+second\n'
              '*** End Patch',
        },
        result: 'ok',
      ),
    ]);
    expect(edits.map((e) => (e.path, e.added, e.removed)),
        [('lib/a.dart', 1, 2), ('lib/b.dart', 2, 0)]);
    expect(edits.first.hunks, hasLength(2));
  });

  test('shared indentation goes, relative indentation stays', () {
    final hunk = EditHunk(
      removed: '    child: A(\n\n      b,',
      added: '    child: C(\n      d,',
    ).dedented;
    expect(hunk.removed, 'child: A(\n\n  b,');
    expect(hunk.added, 'child: C(\n  d,');
  });
}
