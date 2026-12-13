"""The link checker's rules, without network or Dart."""

import importlib.util
import json
import sys
import tempfile
import unittest
from pathlib import Path


SPEC = importlib.util.spec_from_file_location(
    'verify_links', Path(__file__).with_name('verify-links.py'))
links = importlib.util.module_from_spec(SPEC)
# dataclasses resolves a class's annotations through sys.modules.
sys.modules[SPEC.name] = links
SPEC.loader.exec_module(links)


class LinkRulesTest(unittest.TestCase):
    def tree(self, files):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        root = Path(directory.name)
        for path, text in files.items():
            (root / path).parent.mkdir(parents=True, exist_ok=True)
            (root / path).write_text(text, encoding='utf-8')
        return links.Tree.holding(root, files)

    def issues(self, files):
        return [
            (issue.rule, issue.source, issue.line)
            for issue in links.check(self.tree(files))
        ]

    def test_published_readme_destinations_still_exist(self):
        # pub.dev preserves these main links in the core, CLI and embeddings
        # READMEs for 0.4.0 and 0.5.0-beta.1, even after a source migration.
        tree = links.read_tree(Path(__file__).resolve().parents[2])
        for filename in (
            '0009-local-knowledge-retrieval.md',
            '0010-wayfinder-cli.md',
            '0011-wayfinder-mcp.md',
            '0012-wayfinder-graph-projection.md',
            '0017-dense-only-retrieval.md',
            '0018-embeddable-libraries.md',
            '0019-profile-aware-writes.md',
            '0020-programmatic-adoption.md',
        ):
            self.assertIn('docs/adr/' + filename, tree.paths)
        self.assertIn('ARCHITECTURE.md', tree.paths)
        self.assertIn(
            'embeddable-libraries-and-host-ownership-adr-0018-adr-0023',
            links.heading_slugs(tree.text('ARCHITECTURE.md')))

    def test_relative_link_resolves_from_the_page_and_a_leading_slash_from_the_root(self):
        files = {
            'README.md': '[a](docs/a.md)\n',
            'docs/a.md': (
                '# Top\n'
                '[sibling](b.md) [up](../README.md) [root](/docs/b.md)\n'
                '[directory](../docs/) [here](#top) ![image](b.md)\n'
                '\n'
                '[defined]: b.md\n'
            ),
            'docs/b.md': '',
        }
        self.assertEqual(self.issues(files), [])
        files['docs/a.md'] = '[bundle-absolute](/b.md)\n'
        self.assertEqual(self.issues(files), [('link-resolves', 'docs/a.md', 1)])

    def test_wrapped_destinations_keep_their_opening_line_and_page(self):
        source = 'knowledge/architecture/a.md'
        target = '../retrieval/article.md'
        files = {
            source: f'# Page\n[related](\n  {target}#text\n)\n',
            'knowledge/retrieval/article.md': '# Text\n',
        }
        self.assertEqual(self.issues(files), [])
        files[source] = files[source].replace('#text', '#absent')
        self.assertEqual(self.issues(files), [('anchor-names-a-heading', source, 2)])
        for space in ('', '\n', '\n    '):
            files[source] = f'Before\n[related]({space}../retrieval/missing-trial.md)\n'
            self.assertEqual(self.issues(files), [('link-resolves', source, 2)])

    def test_loose_list_paragraphs_and_nested_items_keep_their_links(self):
        text = (
            '1. Parent\n\n'
            '    [Child](missing.md)\n\n'
            '    - [Nested](\n      nested.md)\n\n'
            '          [Code](ignored.md)\n\n'
            '    [Wrapped](\n    wrapped.md)\n\n'
            'Outside the list.\n\n'
            '    [Code](ignored.md)\n'
        )
        self.assertEqual(
            [(ref.line, ref.written) for ref in links.markdown_references('a.md', text)],
            [(3, 'missing.md'), (5, 'nested.md'), (10, 'wrapped.md')],
        )

    def test_wrapped_links_do_not_cross_code_or_blank_lines(self):
        text = (
            '~~~\n[dead](\nmissing.md)\n~~~\n'
            'Inline `[dead](\nmissing.md)`\n\n'
            '    [dead](\n    missing.md)\n\n'
            '[dead](\n\nmissing.md)\n'
            '[dead](\n~~~\n~~~\nmissing.md)\n'
            '![image](\n<ok.png> "A title") [next](b.md)\n'
        )
        self.assertEqual(
            [(ref.line, ref.written) for ref in links.markdown_references('a.md', text)],
            [(18, 'ok.png'), (19, 'b.md')],
        )

    def test_a_missing_target_and_a_target_above_the_root_are_issues(self):
        tree = self.tree({
            'docs/a.md': 'text\n[gone](nope.md)\n\n[outside](../../outside.md)\n',
        })
        issues = links.check(tree)
        self.assertEqual(
            [(issue.rule, issue.line) for issue in issues],
            [('link-resolves', 2), ('link-resolves', 4)],
        )
        self.assertIn('docs/nope.md, which does not exist', issues[0].message)
        self.assertIn('leaves the repository', issues[1].message)

    def test_anchor_slug_keeps_digits_and_drops_dots(self):
        self.assertEqual(
            links.heading_slugs('### 5.6 Rules and builtins\n'),
            {'56-rules-and-builtins'},
        )
        self.assertEqual(
            links.heading_slugs('## `index-current` and [the log](log.md) ##\n'),
            {'index-current-and-the-log'},
        )
        files = {
            'guide.md': '### 5.6 Rules and builtins\n',
            'README.md': (
                '[rules](guide.md#56-rules-and-builtins)\n'
                '[dotted](guide.md#5.6-rules-and-builtins)\n'
            ),
        }
        self.assertEqual(
            self.issues(files), [('anchor-names-a-heading', 'README.md', 2)])

    def test_duplicate_headings_get_numbered_slugs(self):
        self.assertEqual(
            links.heading_slugs('# Rules\n\n## Rules\n\n## Rules\n'),
            {'rules', 'rules-1', 'rules-2'},
        )

    def test_links_inside_fenced_code_at_any_indentation_are_not_read(self):
        text = (
            '- A list item holds an indented block:\n'
            '\n'
            '  ```md\n'
            '  [dead](in-indented-fence.md)\n'
            '  # Not a heading\n'
            '  ```\n'
            '\n'
            '~~~\n'
            '[dead](in-tilde-fence.md)\n'
            '~~~\n'
            '\n'
            '````\n'
            '```\n'
            '[dead](in-nested-fence.md)\n'
            '````\n'
            '\n'
            'Inline `[dead](in-inline-code.md)` and [live](b.md).\n'
        )
        self.assertEqual(
            [(reference.line, reference.written)
             for reference in links.markdown_references('a.md', text)],
            [(17, 'b.md')],
        )
        self.assertEqual(links.heading_slugs(text), frozenset())

    def test_a_footnote_definition_is_not_a_reference(self):
        text = 'A claim.[^demo-0730]\n\n[^demo-0730]: Reporting demo transcript\n'
        self.assertEqual(list(links.markdown_references('a.md', text)), [])

    def test_self_url_drops_trailing_sentence_punctuation(self):
        text = (
            f'See {links.SELF_URL}docs/install.md. Then read\n'
            f'{links.SELF_URL}docs/install.md#upgrade, which follows.\n'
        )
        self.assertEqual(
            [(reference.target, reference.fragment)
             for reference in links.self_url_references('a.md', text)],
            [('docs/install.md', None), ('docs/install.md', 'upgrade')],
        )

    def test_self_url_in_a_dart_string_is_checked(self):
        files = {
            'docs/install.md': '# Install\n\n## Upgrade\n',
            'lib/update.dart': (
                'final message =\n'
                f"    '({links.SELF_URL}docs/install.md), '\n"
                f"    '({links.SELF_URL}docs/gone.md), '\n"
                f"    '({links.SELF_URL}docs/install.md#upgrade) '\n"
                f"    '({links.SELF_URL}docs/install.md#downgrade)';\n"
            ),
        }
        self.assertEqual(self.issues(files), [
            ('self-url-resolves', 'lib/update.dart', 3),
            ('self-url-resolves', 'lib/update.dart', 5),
        ])

    def test_tree_and_raw_urls_of_main_are_checked(self):
        tree_url, raw_url = links.SELF_PREFIXES[1:]
        files = {
            'packages/cli/pubspec.yaml': (
                f'repository: {tree_url}packages/cli\n'
                f'homepage: {tree_url}packages/gone\n'
            ),
            'README.md': (
                f'curl -fsSL {raw_url}tool/install.sh | sh\n'
                f'curl -fsSL {raw_url}tool/install-gone.sh | sh\n'
            ),
            'tool/install.sh': '',
        }
        self.assertEqual(self.issues(files), [
            ('self-url-resolves', 'README.md', 2),
            ('self-url-resolves', 'packages/cli/pubspec.yaml', 2),
        ])

    def test_profile_rule_without_a_heading_is_an_issue(self):
        package = json.dumps({
            'docs': f'{links.SELF_URL}profile/README.md',
            'rules': [{'id': 'has-a-heading'}, {'id': 'has-no-heading'}],
        }, indent=2)
        files = {
            'profile/wayfinder-profile.json': package,
            'profile/README.md': '## Rules\n\n### has-a-heading\n',
        }
        issues = links.check(self.tree(files))
        self.assertEqual(
            [(issue.rule, issue.source) for issue in issues],
            [('rule-help-link-lands', 'profile/wayfinder-profile.json')],
        )
        self.assertIn('has-no-heading', issues[0].message)
        self.assertIn(
            'has-no-heading', package.splitlines()[issues[0].line - 1])

    def test_unchecked_sources_are_not_read_but_remain_valid_targets(self):
        fixture = 'packages/a/test/fixtures/bundle/note.md'
        files = {
            fixture: '[dead](nope.md)\n',
            'profiles/a/versions/old.md': '[dead](nope.md)\n',
            'README.md': f'[fixture]({fixture}#no-such-heading)\n',
        }
        self.assertEqual(self.issues(files), [])
        files['README.md'] = '[fixture](packages/a/test/fixtures/bundle/gone.md)\n'
        self.assertEqual(self.issues(files), [('link-resolves', 'README.md', 1)])

    def test_a_code_path_in_knowledge_must_exist(self):
        files = {
            'tool/objectbox/manifest.json': '',
            'knowledge/a.md': (
                'Read `tool/objectbox/manifest.json` and `tool/objectbox/`.\n'
                'The manifest was `tool/objectbox_assets/manifest.json`.\n'
                'Package-relative `test/goldens/`, a placeholder `tool/<code>`\n'
                'and a command `tool/objectbox/manifest.json --check` are not read.\n'
                'A line reference `tool/gone.py:12` is not read.\n'
                'A placeholder `tool/.../gone.md` is not read.\n'
                '```sh\n'
                'cat `tool/gone.json`\n'
                '```\n'
            ),
            'docs/a.md': '`tool/gone.json` outside knowledge/ is not read.\n',
        }
        issues = links.check(self.tree(files))
        self.assertEqual(
            [(issue.rule, issue.source, issue.line) for issue in issues],
            [('code-path-exists', 'knowledge/a.md', 2)],
        )
        self.assertIn('tool/objectbox_assets/manifest.json', issues[0].message)


if __name__ == '__main__':
    unittest.main()
