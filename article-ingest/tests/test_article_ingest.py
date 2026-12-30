"""Offline behavior checks; no real vault or network writes."""
import argparse
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location("ingest", Path(__file__).parents[1] / "scripts/article_ingest.py")
a = importlib.util.module_from_spec(spec)
spec.loader.exec_module(a)
ID = "6ad0d9200000000018013158"
URL = "https://www.xiaohongshu.com/explore/" + ID
REAL_REVIEW_BATCH = a.review_batch


def review_result(entries, context, record):
    return {"pages": [{"page": e["page"], "text": e["ocr"] or f"Repaired {e['page']}",
                       "unreadable": False, "join_previous": False, "join_separator": "", "changes": []} for e in entries]}


def page(images=2, **extra):
    note = {"noteId": ID, "type": "normal", "title": "Sample", "desc": "undefined 正文",
            "user": {"nickName": "Author"}, "time": 1792071968000,
            "imageList": [{"url": f"https://example.com/{n}.jpg"} for n in range(images)], **extra}
    return '<script>window.__INITIAL_STATE__=' + json.dumps({"note": {"noteDetailMap": {ID: {"note": note}}}})[:-1] + ',"unused":undefined}</script>'


class WechatShortTests(unittest.TestCase):
    url = "https://mp.weixin.qq.com/s/abcdefgh"
    intro = r"item_show_type: '8', content_noencode: '原文\x0a第二行', "

    def test_only_direct_urls_in_source_order_including_repeats(self):
        page = self.intro + r"""picture_page_info_list: [
            {cdn_url: 'https://img/b?wx_fmt=jpeg\x26amp;from=appmsg', width: '1280' * 1,
             poi_info: [], wxa_info: [{title: 'it\'s ], }', cdn_url: 'https://ad'}],
             watermark_info: {cdn_url: 'https://watermark'}, share_cover: {cdn_url: 'https://cover'}},
            {original_info: {cdn_url: 'https://other'}, "cdn_url": "https:\/\/img/a?x=1\u0026amp;y=2"},
            {cdn_url: 'https://img/b?wx_fmt=jpeg&amp;from=appmsg'},
        ], next: {cdn_url: 'https://outside'}"""
        result = a.process({"http": 200, "html": page}, self.url)
        self.assertEqual(result["kind"], "short")
        self.assertEqual(result["meta"]["title"], "原文")
        b = "![](https://img/b?wx_fmt=jpeg&from=appmsg)"
        self.assertEqual(result["body"], f"原文\n第二行\n\n{b}\n\n![](https://img/a?x=1&y=2)\n\n{b}")

    def test_empty_and_single_picture(self):
        for kind, pics, suffix in [("10", "[]", ""), ("8", "[{cdn_url:'https://img/a'}]", "\n\n![](https://img/a)")]:
            page = self.intro.replace("'8'", repr(kind)) + "picture_page_info_list: " + pics
            self.assertEqual(a.process({"http": 200, "html": page}, self.url)["body"], "原文\n第二行" + suffix)

    def test_incomplete_list_stops_ingest_before_draft_or_write(self):
        first = "[{cdn_url:'https://img/1', poi_info: [], wxa_info: []},"
        for data in ("", "null", first, first + "{cdn_url:'https://img/2'}", first + "{poi_info:[}]",
                     first + "{cdn_url:'unterminated}]", first + "{share_cover:{cdn_url:'https://cover'}}]",
                     first + "{cdn_url:''}]", first + "{cdn_url:'https://a',cdn_url:'https://b'}]",
                     first + ",]", first + "null]", "[] .concat(more)"):
            page = self.intro + ("picture_page_info_list: " + data if data else "")
            with self.subTest(data=data), tempfile.TemporaryDirectory() as td, \
                    patch.object(a, "lookup", return_value=[]), patch.object(a, "cmd_write") as write, \
                    patch.object(a, "remote_os", return_value="windows"), \
                    patch.object(a, "win_fetch_page", return_value={"http": 200, "html": page}):
                work = Path(td) / "draft"
                with self.assertRaises(a.Fail) as err:
                    a.cmd_ingest(argparse.Namespace(url=self.url, fetch="ssh:test", gate="local", work=work))
                self.assertEqual(err.exception.code, 1)
                self.assertEqual(err.exception.payload["status"], "convert_failed")
                self.assertIn("picture_page_info_list", err.exception.payload["detail"])
                self.assertFalse(work.exists())
                write.assert_not_called()

    def test_proxy_preserves_picture_failure_instead_of_trying_next_route(self):
        page = self.intro + "picture_page_info_list: [{cdn_url:'https://img/1'}, {}]"
        with patch.object(a, "run_curl", return_value={"http": 200, "html": page}), self.assertRaises(a.Fail) as remote:
            a.attempt_local(self.url)
        with patch.object(a, "remote_os", return_value="posix"), \
                patch.object(a, "proxy_call", return_value=remote.exception.payload) as proxy, \
                self.assertRaises(a.Fail) as caught:
            a.cmd_fetch(argparse.Namespace(url=self.url, fetch="ssh:first,ssh:next", no_lookup=True))
        proxy.assert_called_once()
        self.assertEqual(caught.exception.payload["status"], "convert_failed")
        self.assertIn("image 2", caught.exception.payload["detail"])


class WechatTailTests(unittest.TestCase):
    promo = ("以上，既然看到这里了，如果觉得不错，随手点个赞、在看、转发三连吧，"
             "如果想第一时间收到推送，也可以给我个星标⭐～")
    farewell = "谢谢你看我的文章，我们，下次再见。"

    def test_dislike_only_as_trailing_ui(self):
        body = "问他喜欢吗？\n\n不喜欢\n\n那就不喜欢。"
        for footer in ("不喜欢", "阅读原文\n\n不喜欢\n\n继续滑动看下一个", "不喜欢\n知道了\n\n微信扫一扫关注该公众号"):
            with self.subTest(footer=footer):
                self.assertEqual(a.trim_wechat(body + "\n\n" + footer), body)
        self.assertEqual(a.trim_wechat("我不喜欢"), "我不喜欢")

    def test_signature_with_plain_and_escaped_credits(self):
        body = "我想，这可能才是AI带给这个世界，最值得期待的礼物。"
        for mark, quote, ui in [("******", "\\>/", "\n\n不喜欢"), ("", ">/", "")]:
            block = (f"{mark}{self.promo}{self.farewell}{mark}\n\n{quote} 作者：甲、乙\n\n"
                     f"{quote} 投稿或爆料，请联系邮箱：tips@example.org{ui}")
            self.assertEqual(a.trim_wechat(body + "\n\n" + block), body)

    def test_split_signature_preserves_last_bold_paragraph_and_image(self):
        body = "**望周知！**\n\n![](last.jpg)"
        signature = f"**{self.promo}**\n\n**{self.farewell}**"
        self.assertEqual(a.trim_wechat(body + "\n\n" + signature + "\n\n不喜欢"), body)
        quoted = signature + "\n\n随后是正文。"
        self.assertEqual(a.trim_wechat(quoted), quoted)

    def test_credits_are_not_generic_promotions(self):
        for credit in ("作者：甲", r"\>/ 作者：甲", "联系方式：author@example.org", "配图：《电影》"):
            body = "这是结语。\n\n" + credit
            footer = "\n\n**商业合作** ：biz@example.org\n\n投稿或其他事宜：tips@example.org\n\n不喜欢"
            self.assertEqual(a.trim_wechat(body + footer), body)

    def test_giveaway_requires_the_whole_footer(self):
        body = "只能说，我爱这个魔幻的世界。"
        footer = ("\n\n**\\--------**\n\n***点击关注下方账号***\n你将感受到一个朋克的灵魂\n且每篇文章 **都有惊喜***"
                  "\n**\\--------  \n**\n感谢大家一直以来的阅读、在看和转发，参与抽奖！\n"
                  "注意，后台回复【暗号】即可参与抽奖。\n后台回复（不是评论区，是后台）即可参与抽奖。\n"
                  "就像大家之前回复摸鱼一样。\n![](promo.gif)\n**【我爱这个魔幻的世界】**\n![](qr.png)")
        self.assertEqual(a.trim_wechat(body + footer + "\n不喜欢"), body)
        self.assertEqual(a.trim_wechat(body + footer + "\n还有后记。"), body + footer + "\n还有后记。")

    def test_promotion_does_not_absorb_copyright_or_ordinary_keywords(self):
        body = "我正在看书。\n\n**版权说明：欢迎个人转发，未经授权不得转载。**"
        for footer in ("欢迎扫码关注\n![](code.jpg)", "**🌟 点亮星标 🌟**\n**科技前沿进展每日见**",
                       "长按下方图片关注我们\n![](code.jpg)\n微信实行乱序推送，常点“在看”"):
            self.assertEqual(a.trim_wechat(body + "\n\n" + footer + "\n不喜欢"), body)
        self.assertEqual(a.trim_wechat("我正在看书。\n不喜欢"), "我正在看书。")

    def test_stored_note_remains_an_exact_prefix(self):
        body = "---\r\nsource: test\r\n---\r\n\r\n\r\n在小说阅读器读本章\r\n\r\n正文  \r\n"
        cleaned = a.trim_wechat_tail(body + "\r\n不喜欢\r\n")
        self.assertEqual(cleaned, body)
        self.assertEqual(a.trim_wechat_tail(cleaned), body)
        self.assertEqual(a.trim_wechat_tail(body + "\r\n"), body + "\r\n")

    def test_account_footers_stop_at_credits_and_references(self):
        body = "作者：甲\n\n**参考资料**\n\n![](figure.png)"
        for block in (
            "**关注** **《知识分子》视频号**\n\n**get更多有趣、有料的科普内容**",
            "喜欢我们的分享，欢迎星标夕小瑶，\n\n一起发现 AI 的更多可能。\n![设为星标](guide.png)",
            "我们同时提供专业的心理教练服务\n欢迎使用知我心理小程序或知我心理APP\n![](qr.png)",
            "**一键三连** **「点赞」「转发」「小心心」**\n**欢迎在评论区留下你的想法！**\n"
            "— **完** —\n**🌟 点亮星标 🌟**\n**科技前沿进展每日见**",
        ):
            with self.subTest(block=block):
                note = body + "\n\n" + block
                self.assertEqual(a.trim_wechat(note + "\n\n不喜欢"), body)
                self.assertEqual(a.trim_wechat(note + "\n\n后记"), note + "\n\n后记")


class WechatConversion(unittest.TestCase):
    @staticmethod
    def fake_defuddle(html_path, as_json=False):
        """Drop SVG and tags the way defuddle does, and escape backslashes like its Markdown step."""
        text = a.re.sub(r"<svg.*?</svg>|<script.*?</script>", "", Path(html_path).read_text(encoding="utf-8"), flags=a.re.S)
        text = a.re.sub(r"</?(?:p|section)\b[^>]*>", "\n\n", text)
        return a.html.unescape(a.re.sub(r"<[^>]+>", "", text)).replace("\\", "\\\\")

    def convert(self, content, convert=None):
        page = ('<script>var msg_title = \'T\'; var ct = "1798000000";</script>'
                f'<div id="js_content"><p>{"正文" * 120}</p>{content}</div>')
        with patch.object(a, "classify", return_value=("article", "")), \
                patch.object(a, "defuddle", side_effect=convert or self.fake_defuddle):
            return a.process({"html": page, "http": 200}, "https://mp.weixin.qq.com/s/x")["body"]


class WechatBodyTests(WechatConversion):
    url = "https://mp.weixin.qq.com/s/synthetic"
    pictures = ('<p>左<img data-src="https://img.test/1?a=1&amp;b=2" src="about:blank" '
                'style="line-height:32px!important">右</p>'
                '<section class="social share related terms"><p><img style="min-height:1px" '
                'src="https://img.test/2">第一本</p><p><img style="border-width:1px;width:30%" '
                'data-src="https://img.test/3">第二本</p></section>'
                '<p><img width="29" height="28" src="https://img.test/2"></p>')

    def test_visible_pictures_and_captions_in_reading_order(self):
        md = self.convert(self.pictures)
        self.assertEqual("".join(md.split()), "正文" * 120 + "左![](https://img.test/1?a=1&b=2)右"
                         "![](https://img.test/2)第一本![](https://img.test/3)第二本![](https://img.test/2)")

    def test_image_only_article_with_empty_editor_slot(self):
        page = ('<meta property="og:title" content="T"><div id="js_content">'
                '<img src="https://img.test/a(1)" title="插图" alt="甲[乙]">'
                '<img class="rich_pages wxw-img" /></div>')
        with patch.object(a, "defuddle", side_effect=self.fake_defuddle):
            out = a.process({"http": 200, "html": page}, self.url)
        self.assertEqual(out["body"], r'![甲\[乙\]](https://img.test/a%281%29 "插图")')

    def test_highlighted_code_keeps_whole_lines_and_blank_lines(self):
        block = ('<pre class="code-snippet__js" data-lang="python">'
                 '<code>输出<span>5000</span>到<span>7000</span>字</code>'
                 '<code><br/></code><code><br/></code><code>print("&lt;```")</code></pre>')
        md = self.convert(block + '<p>末段</p>')
        self.assertTrue(md.endswith('````python\n输出5000到7000字\n\n\nprint("<```")\n````\n\n末段'), md)

    def test_call_to_action_must_be_a_complete_suffix(self):
        footer = "<p>秒追ASI</p><p>⭐ 点赞、转发、在看一键三连 ⭐</p>"
        self.assertNotIn("秒追", self.convert(footer))
        self.assertIn("秒追", self.convert(footer + "<p>作者后记</p>"))

    def test_diagram_labels_match_decoded_text_only(self):
        source = a.WechatInventory('<svg><text>&lt; 180°</text></svg>')
        source.verify('<svg><text>&lt; 180°</text></svg>')
        with self.assertRaises(a.Fail):
            source.verify('<svg title="&lt; 180°"></svg>')

    @unittest.skipUnless(os.environ.get("ARTICLE_INGEST_TEST_NODE") == "1", "requires cached defuddle")
    def test_real_node_renderer_with_heading_and_scored_section(self):
        page = ('<meta property="og:title" content="T"><div id="js_content"><h1>题记</h1>'
                + self.pictures + '<h3>结语</h3></div><p>外部按钮</p>')
        with patch.dict(os.environ, npm_config_offline="true"):
            md = a.process({"http": 200, "html": page}, self.url)["body"]
        self.assertEqual("".join(md.split()), "##题记左![](https://img.test/1?a=1&b=2)右"
                         "![](https://img.test/2)第一本![](https://img.test/3)第二本![](https://img.test/2)###结语")

    def test_body_only_including_initially_hidden_root_and_nested_divs(self):
        page = ('<meta property="og:title" content="T"><img><div data-formula="outside">页面菜单</div>'
                '<div id="js_content" style="visibility:hidden;opacity:0"><div>正文</div>'
                '<div hidden><div><img>隐藏</div></div><script>不要</script><style>样式</style>'
                '<span style="DISPLAY: none !important">隐藏</span><img hidden>'
                '<iframe src="https://example.org"></iframe><p>末段</p></div><div>页面按钮</div>')
        with patch.object(a, "defuddle", side_effect=self.fake_defuddle):
            out = a.process({"http": 200, "html": page}, self.url)
        self.assertEqual(out["body"], "正文\n\n末段")

    def test_bad_boundary_or_missing_source_never_uses_page_fallback(self):
        for markup in ('<div id="js_content">缺尾', '<div id="js_content"></div>' * 2,
                       '<div id="js_content"><img alt="没有地址"></div>'):
            with self.subTest(markup=markup), patch.object(a, "defuddle") as convert, self.assertRaises(a.Fail) as err:
                a.process({"http": 200, "html": markup + 'msg_title'}, self.url)
            self.assertEqual(err.exception.payload["status"], "convert_failed")
            convert.assert_not_called()

    def test_missing_image_paragraph_or_repeated_line_stops_ingest_before_draft(self):
        page = ('<meta property="og:title" content="T"><div id="js_content"><p>' + "正文" * 200
                + "</p>" + self.pictures + "<p>同一句</p><p>同一句</p></div>")
        for pattern, detail in [(r"WXIMAGE\w+?N1E", "image 2"), ("第二本", "第二本"), ("同一句", "同一句")]:
            def damage(path):
                return a.re.sub(pattern, "", self.fake_defuddle(path), count=1)

            with self.subTest(pattern=pattern), tempfile.TemporaryDirectory() as td, \
                    patch.object(a, "lookup", return_value=[]), patch.object(a, "remote_os", return_value="windows"), \
                    patch.object(a, "win_fetch_page", return_value={"http": 200, "html": page}), \
                    patch.object(a, "defuddle", side_effect=damage), patch.object(a, "cmd_write") as write:
                work = Path(td) / "draft"
                with self.assertRaises(a.Fail) as err:
                    a.cmd_ingest(argparse.Namespace(url=self.url, fetch="ssh:test", gate="local", work=str(work)))
                self.assertEqual(err.exception.payload["status"], "convert_failed")
                self.assertIn(detail, err.exception.payload["detail"])
                self.assertFalse(work.exists())
                write.assert_not_called()

    def test_moving_a_caption_across_an_image_or_reordering_images_fails(self):
        for change in (lambda s: s.replace("左", "") + "左",
                       lambda s: s.replace("N0E", "N4E").replace("N1E", "N0E").replace("N4E", "N1E"),
                       lambda s: s + s):
            with self.assertRaises(a.Fail):
                self.convert(self.pictures, lambda path: change(self.fake_defuddle(path)))

    def test_quoted_ui_is_text_and_only_promotion_images_are_trimmed(self):
        source = "<p>开头</p><p>在小说阅读器读本章</p><p>知道了</p><p>微信扫一扫</p>"
        body = self.convert(source + self.pictures + '<p>欢迎扫码关注</p><p><img src="https://img.test/ad"></p>')
        self.assertIn("开头\n\n在小说阅读器读本章\n\n知道了\n\n微信扫一扫", body)
        self.assertEqual(body.count("!["), 4)
        self.assertNotIn("关注", body)


class WechatFormulaTests(WechatConversion):
    """data-formula nodes: SVG in the page, LaTeX in the attribute (CLAUDESKILLS-117)."""
    nested = ('<span style="cursor:pointer;" data-formula="{0}"><span data-formula="{0}">'
              '<svg><g><path d="M1"/></g></svg></span></span>')
    motion = ("\\begin{aligned}\n\\dot{\\mathbf p}(t)&amp;=\\mathbf v(t),\\\\\n"
              "m\\dot{\\mathbf v}(t)&amp;=m\\mathbf g.\n\\end{aligned}\n")

    def test_nested_inline_and_block_formula_appear_once(self):
        body = self.convert("<p>设羽毛球的三维位置为&nbsp;" + self.nested.format("\\mathbf p(t)") + "，速度为"
                            + self.nested.format("\\mathbf v(t)") + "。</p>\n"
                            f'<section data-formula="{self.motion}" style="display: block;">'
                            "<section><svg><path/></svg></section></section><p>其中</p>")
        self.assertIn("三维位置为\xa0$\\mathbf p(t)$，速度为$\\mathbf v(t)$。", body)
        block = "$$\n" + self.motion.replace("&amp;", "&").strip() + "\n$$"
        self.assertIn("\n\n" + block + "\n\n", body)
        self.assertEqual([body.count(x) for x in ("$\\mathbf p(t)$", "\\begin{aligned}", "FORMULA")], [1, 1, 0])

    def test_adjacent_table_and_void_formulas_stay_parseable(self):
        body = self.convert('<p>由<img data-formula="a"><img data-formula="b">2 得</p>')
        self.assertIn("由$a$ $b$ 2 得", body)
        body = self.convert('<p>| <span data-formula="\\|x\\|_2">x</span> | <span data-formula="|y|">y</span> |</p>')
        self.assertIn("| $\\Vert x\\Vert _2$ | $\\vert y\\vert $ |", body)

    def test_formula_lost_in_conversion_stops_instead_of_leaving_a_gap(self):
        with self.assertRaises(a.Fail) as caught:
            self.convert(self.nested.format("E=mc^2"), lambda *_: "正文" * 200)
        self.assertIn("E=mc^2", caught.exception.payload["detail"])

    def test_page_without_formula_is_untouched(self):
        page = '<p>价格 $5 | a_b</p><script>x = "data-formula=\\x22m\\x22"</script>'
        self.assertEqual(a.hide_formulas(page), (page, {}))
        self.assertEqual(a.restore_formulas("a\r\n$5\\_", {}), "a\r\n$5\\_")


class WechatMathJaxTests(WechatConversion):
    @staticmethod
    def node(kind, *children):
        return f'<g data-mml-node="{kind}">{"".join(children)}</g>'

    @classmethod
    def glyph(cls, kind, text):
        return cls.node(kind, *(f'<path data-c="{ord(c):X}" d="M1"/>' for c in text))

    @classmethod
    def svg(cls, *children):
        return '<svg xmlns="http://www.w3.org/2000/svg"><g>' + cls.node("math", *children) + '</g></svg>'

    def test_twenty_one_positions_including_radical_units_and_bold_lines(self):
        n, g = self.node, self.glyph
        one = g("mn", "1")
        reciprocal = self.svg(n("mfrac", one, g("mi", "𝑒"), "<rect/>"), g("mo", "="), g("mn", "36.7879"), g("mi", "%"))
        root = n("msqrt", "<g>", one, g("mo", "−"), g("mn", "0.37"), "</g>", g("mo", "√"), "<rect/>")
        wait = self.svg(n("msub", g("mi", "𝑇"), n("TeXAtom", g("mn", "10"))), g("mo", "="),
                        n("mfrac", one, root), g("mo", "≈"), g("mn", "1.26"),
                        n("mtext", "<text><tspan>分</tspan></text><text>钟</text>"))
        rows = "".join(f"<p>{self.svg(g('mn', str(i)))}</p>" for i in range(19))
        body = self.convert(f"<p>倒数为：</p><p>{reciprocal}</p>{rows}<p>解得：</p><p>**{wait}**</p>")
        expected = [r"\frac{1}{e}=36.7879\%", *map(str, range(19)), r"T_{10}=\frac{1}{\sqrt{1-0.37}}\approx 1.26\text{分钟}"]
        self.assertEqual(a.re.findall(r"(?m)^\$\$\n(.+)\n\$\$$", body), expected)
        self.assertIn("倒数为：\n\n$$", body)
        self.assertIn("解得：\n\n$$", body)
        self.assertNotRegex(body, r"svg|data-mml-node|data-c|FORMULA")

    def test_inline_limit_fraction_power_and_log(self):
        n, g = self.node, self.glyph
        var = g("mi", "𝑁")
        limit = n("munder", g("mo", "lim"), n("TeXAtom", var, g("mo", "→"), g("mi", "∞")))
        base = n("mrow", g("mo", "("), g("mn", "1"), g("mo", "−"), n("mfrac", g("mi", "𝜆"), var), g("mo", ")"))
        expr = self.svg(limit, n("msup", base, var), g("mo", "="), n("msup", g("mi", "𝑒"), n("TeXAtom", g("mo", "−"), g("mi", "𝜆"))))
        log = self.svg(g("mi", "ln"), g("mo", "\u2061"), g("mn", "10"))
        body = self.convert(f"<p>由{expr}，取{log}。</p>")
        self.assertIn(r"由$\lim_{N\to \infty}\left(1-\frac{\lambda}{N}\right)^N=e^{-\lambda}$，取$\ln 10$。", body)

    def test_mixed_sources_and_unrelated_svg(self):
        icon = '<svg><path data-c="31"/></svg>'
        sample = '<script>const example = \'<svg><g data-mml-node="math"></g></svg>\';</script>' + icon
        self.assertEqual(a.hide_formulas(sample), (sample, {}))
        expr = self.svg(self.glyph("mi", "𝑥"))
        body = self.convert(f'<p>原式<span data-formula="y_1">{self.svg()}</span>，另有{expr}。</p>')
        self.assertIn("原式$y_1$，另有$x$。", body)
        code = WechatCodeTableTests.table("1<br>2", expr + "<br>y")
        self.assertEqual(a.hide_code_tables(code), (code, {}))
        fraction = WechatFractionTests.fraction.format(expr, "乙")
        self.assertIn("($x$) ÷ (乙)", self.convert(WechatFractionTests.table(fraction)))

    def test_mathjax_container_cannot_swallow_placeholder_or_duplicate_assistive_text(self):
        x = self.node("mi", '<use data-c="1D465" xlink:href="#x"/>')
        expr = self.svg(self.node("msubsup", x, self.glyph("mn", "2"), self.glyph("mi", "𝑖")))
        for tag in ('mjx-container jax="SVG"', 'span class="extra MathJax"'):
            page = f'设<{tag}>{expr}<mjx-assistive-mml>extra</mjx-assistive-mml></{tag.split()[0]}>。'
            hidden, formulas = a.hide_formulas(page)
            self.assertEqual(a.restore_formulas(hidden, formulas), r"设$x_{i}^{2}$。")

    def test_incomplete_structure_and_missing_or_invalid_glyphs_fail_closed(self):
        one = self.glyph("mn", "1")
        for child in ("", self.node("mspace"), self.node("mfrac", one), self.node("unknown", one), self.node("mi"),
                      self.node("mn", self.node("mfrac", one, one)),
                      self.node("mn", '<path data-c="31"/><path/>'), self.node("mi", '<use data-c="xyz"/>'),
                      self.node("mi", '<path data-c="110000"/>'), self.node("mi", '<path data-c="D800"/>')):
            with self.subTest(child=child), self.assertRaises(a.Fail) as caught:
                self.convert(self.svg(child))
            self.assertEqual(caught.exception.payload["status"], "convert_failed")
        with self.assertRaises(a.Fail):
            self.convert(self.svg(one).replace("</svg>", ""))

    def test_lost_repeated_swapped_or_trimmed_tokens_fail(self):
        content = self.svg(self.glyph("mi", "a")) + "和" + self.svg(self.glyph("mi", "b"))
        for order in ((1,), (0, 1, 1), (1, 0)):
            def convert(path):
                tokens = self.fake_defuddle(path).splitlines()[-1].split("和")
                return "正文" * 200 + "和".join(tokens[i] for i in order)

            with self.subTest(order=order), self.assertRaises(a.Fail) as caught:
                self.convert(content, convert)
            self.assertEqual(caught.exception.payload["status"], "convert_failed")
        with self.assertRaises(a.Fail):
            self.convert("<p>欢迎关注我们，" + content + "</p>")
        with self.assertRaises(a.Fail):
            self.convert(content, lambda path: self.fake_defuddle(path) + content)

    def test_bypassed_protection_stops_ingest_before_draft_or_write(self):
        page = '<div id="js_content">msg_title' + "正文" * 200 + self.svg(self.glyph("mn", "1")) + "</div>"
        with tempfile.TemporaryDirectory() as td, patch.object(a, "lookup", return_value=[]), \
                patch.object(a, "remote_os", return_value="windows"), patch.object(a, "cmd_write") as write, \
                patch.object(a, "win_fetch_page", return_value={"http": 200, "html": page}), \
                patch.object(a, "hide_formulas", side_effect=lambda html: (html, {})), \
                patch.object(a, "defuddle", side_effect=self.fake_defuddle):
            args = argparse.Namespace(url="https://mp.weixin.qq.com/s/test", fetch="ssh:test", gate="local", work=td)
            with self.assertRaises(a.Fail) as caught:
                a.cmd_ingest(args)
            self.assertEqual(caught.exception.payload["status"], "convert_failed")
            self.assertEqual(list(Path(td).iterdir()), [])
            write.assert_not_called()

    def test_remote_conversion_failure_is_not_a_network_retry(self):
        url = "https://mp.weixin.qq.com/s/test"
        page = '<div id="js_content">msg_title' + self.svg(self.node("mi", "<path/>")) + "</div>"
        with patch.object(a, "run_curl", return_value={"http": 200, "html": page}), self.assertRaises(a.Fail) as remote:
            a.attempt_local(url)
        with patch.object(a, "remote_os", return_value="posix"), patch.object(a, "proxy_call", return_value=remote.exception.payload), \
                self.assertRaises(a.Fail) as caught:
            a.attempt("ssh:test", url)
        self.assertEqual(caught.exception.payload["status"], "convert_failed")


class WechatFractionTests(WechatConversion):
    fraction = ('<span style="display:inline-block; vertical-align: middle;">\n'
                '<span style="padding:2px; border-bottom:1px solid; display:block">{}</span>\n'
                '<span style="display: block">{}</span></span>')

    @staticmethod
    def table(content):
        return f"<table><tbody><tr><td>{content}</td></tr></tbody></table>"

    def test_absolute_values_and_label_stay_together(self):
        fraction = self.fraction.format("<span>M − r</span>", "|M| + |r| + 0.1")
        body = self.convert(self.table(f"<section>日后悔度 = {fraction} （1）</section>"))
        self.assertIn("日后悔度 = (M − r) ÷ (|M| + |r| + 0.1) （1）", body)

    def test_only_fraction_spans_change_among_wrappers_numbers_and_line_breaks(self):
        sub = '<sub style="color:red"><span>q−4</span></sub>'
        first = self.fraction.format(f"R<sub>q</sub>&nbsp;− R{sub}", f"Y{sub}")
        second = self.fraction.format("销售额", "营业收入")
        label = '<span style="display:inline-block;vertical-align:middle">（2）</span>'
        page = self.table(f'<span style="display:inline-block">变化 = {first}{label}</span>'
                          f'<section><span><br /></span>占比 = {second}（3）<br>稳定性 = −Std₃ᵧ(占比)（4）</section>')
        hidden, fractions = a.hide_fractions(page)
        self.assertEqual(len(fractions), 2)
        expected = page.replace(first, "(R<sub>q</sub> − R<sub>q−4</sub>) ÷ (Y<sub>q−4</sub>)")
        self.assertEqual(a.restore_fractions(hidden, fractions), expected.replace(second, "(销售额) ÷ (营业收入)"))

    def test_data_formula_takes_precedence_and_can_also_be_an_operand(self):
        fraction = self.fraction.format('<img data-formula="x_1">', '量<sup>2</sup>')
        body = self.convert(self.table(f'<span data-formula="y">{fraction}</span> 和 {fraction}'))
        self.assertIn("$y$ 和 ($x_1$) ÷ (量<sup>2</sup>)", body)

    def test_borders_and_lookalikes_are_not_fractions(self):
        f = self.fraction.format("甲", "乙")
        for page in (f, '<table><tr><th>指标</th><td style="border-bottom:1px solid">价格</td></tr></table>',
                     self.table(f).replace("</td>", "</td><td>价格</td>"),
                     self.table(f.replace("middle", "top")), self.table(f.replace("1px solid", "none")),
                     self.table(f.replace("1px solid", "0px solid")), self.table(f.replace("甲", "<img>")),
                     self.table(f.replace("display: block", "display: block; border-bottom:1px solid")),
                     self.table(f.replace("乙", "")), self.table(f.replace("乙", '乙</span><span style="display:block">丙')),
                     self.table(f.replace("display:block", "display:inline")), self.table(self.table(f))):
            with self.subTest(page=page):
                self.assertEqual(a.hide_fractions(page), (page, {}))

    def test_missing_duplicated_or_swapped_fractions_stop_conversion(self):
        page = self.table(self.fraction.format("甲", "乙") + " 和 " + self.fraction.format("丙", "丁"))
        for order in ((0,), (0, 1, 1), (1, 0)):
            def convert(path):
                tokens = self.fake_defuddle(path).splitlines()[-1].split(" 和 ")
                return "正文" * 200 + " 和 ".join(tokens[i] for i in order)

            with self.subTest(order=order), self.assertRaises(a.Fail) as caught:
                self.convert(page, convert)
            self.assertEqual(caught.exception.payload["status"], "convert_failed")


class WechatCodeTableTests(WechatConversion):
    @staticmethod
    def table(*cells, caption="↔ 左右滑动查看完整代码"):
        row = "".join(f'<td style="font-family: Consolas, monospace">{cell}</td>' for cell in cells)
        return f'<p><span>{caption}</span></p>\n<section><table><tr>{row}</tr></table></section>'

    def test_two_columns_keep_indentation_entities_and_consecutive_blank_lines(self):
        content = self.table("82<br>83<br>84<br>85",
                             "def f(x):<br><br/><br  /><span>&nbsp; &nbsp; return x_1 &lt; 2 &amp; x | 1</span>")
        body = self.convert('<p>设<img data-formula="x_1"> 为输入。</p>' + content)
        self.assertIn("设$x_1$ 为输入。", body)
        self.assertIn("82–85\n\n```python\ndef f(x):\n\n\n    return x_1 < 2 & x | 1\n```", body)

    def test_inline_number_padding_is_separate_from_source_indent(self):
        caption = "main.py 第 99–101 行 · 左右滑动查看完整代码"
        body = self.convert(self.table("&nbsp;99 &nbsp; &nbsp; &nbsp;if ok:<br>100 &nbsp;<br>"
                                       "101 &nbsp; &nbsp; &nbsp; &nbsp; &nbsp;run()", caption=caption))
        self.assertIn(caption + "\n\n```python\n    if ok:\n\n        run()\n```", body)

    def test_number_spans_keep_leading_zeroes_gaps_and_unnumbered_lines(self):
        t = self.table("<span><span>029</span></span><section>&nbsp;def f():<br>"
                       "<span>030</span>&nbsp; &nbsp; &nbsp;x = 1<br><br>"
                       "<span>034</span>&nbsp; &nbsp; &nbsp;return x</section>")
        body = self.convert(t + self.table("41&nbsp;a<br>42&nbsp; &nbsp; b"))
        self.assertIn("029–030、034\n\n```python\ndef f():\n    x = 1\n\n    return x\n```", body)
        self.assertIn("41–42\n\n```\na\n   b\n```", body)

    def test_data_tables_and_formula_cells_are_not_code(self):
        for page in (self.table("10<br>20", "100<br>200", caption="收益"),
                     self.table("价格<br>数量", "100<br>200"),
                     self.table("1<br>2", '<img data-formula="x"><br>y'),
                     self.table("1 a<br>2 b").replace("monospace", "serif").replace("Consolas", "Arial"),
                     self.table("1 a<br>2 b").replace("</tr>", "</tr><tr><td>3 c</td></tr>")):
            with self.subTest(page=page):
                self.assertEqual(a.hide_code_tables(page), (page, {}))

    def test_unsafe_fence_and_missing_or_duplicated_placeholder(self):
        table = self.table("1&nbsp;print('```')<br>2&nbsp;done()")
        self.assertIn("````\nprint('```')\ndone()\n````", self.convert(table))
        for convert in (lambda p: "正文" * 200, lambda p: self.fake_defuddle(p) * 2):
            with self.assertRaises(a.Fail) as caught:
                self.convert(table, convert)
            self.assertEqual(caught.exception.payload["status"], "convert_failed")

    def test_misaligned_gutter_or_reordered_blocks_stop_conversion(self):
        with self.assertRaises(a.Fail) as mismatch:
            self.convert(self.table("1<br>2<br>3", "x = 1<br>y = 2"))
        self.assertEqual(mismatch.exception.payload["status"], "convert_failed")
        tables = self.table("1 a<br>2 b") + self.table("3 c<br>4 d")
        with self.assertRaises(a.Fail) as reordered:
            self.convert(tables, lambda p: "\n".join(reversed(self.fake_defuddle(p).splitlines())))
        self.assertEqual(reordered.exception.payload["status"], "convert_failed")


class IngestTests(unittest.TestCase):
    def setUp(self):
        real_find = a.importlib.util.find_spec
        patcher = patch.object(a.importlib.util, "find_spec", side_effect=lambda name: True if name == "rapidocr" else real_find(name))
        patcher.start()
        self.addCleanup(patcher.stop)
        # Every offline test denies the real model transport unless it mocks subprocess explicitly.
        reviewer = patch.object(a, "review_batch", side_effect=review_result)
        self.review_mock = reviewer.start()
        self.addCleanup(reviewer.stop)

    def test_ingest_text_writes_both_notes_and_duplicate_stops_before_fetch(self):
        with tempfile.TemporaryDirectory() as td:
            args = argparse.Namespace(url="https://mp.weixin.qq.com/s/abcdefgh", fetch="ssh:test", gate="local",
                                      no_lookup=False, verify_wait=-1, work=None, image_fetch=None)
            meta = {"title": "Title", "account": "Author", "byline": "", "published": 1792071968, "link": args.url}
            result = {"kind": "article", "meta": meta, "body": "Text body", "chars": 9, "via": "ssh:test"}
            stored = {}

            def gate(spec, req, timeout=1800):
                if req["op"] == "lookup":
                    return {"ok": True, "hits": list(stored)}
                stored[req["path"]] = req["content"]
                return {"ok": True, "status": "created"}

            with patch.dict(os.environ, {"ARTICLE_INGEST_WORK_ROOT": td}), patch.object(a, "gate_call", side_effect=gate), patch.object(a, "attempt", return_value=result) as fetch:
                out = a.cmd_ingest(args)
                self.assertEqual(out["status"], "written")
                self.assertEqual(Path(out["work_dir"]).parent, Path(td))
                self.assertEqual(len(stored), 2)
                self.assertEqual(a.cmd_ingest(args)["status"], "exists")
                self.assertEqual(fetch.call_count, 1)
                self.review_mock.assert_not_called()

    def test_default_work_is_local_archive_outside_cache(self):
        with tempfile.TemporaryDirectory() as td, patch.object(a.Path, "home", return_value=Path(td)), patch.dict(os.environ):
            os.environ.pop("ARTICLE_INGEST_WORK_ROOT", None)
            args = argparse.Namespace(url=URL, fetch="ssh:test", no_lookup=True, verify_wait=-1, work=None)
            with patch.object(a, "attempt", return_value={**a.xhs_content(page(), URL), "via": "ssh:test"}):
                out = a.cmd_fetch(args)
            self.assertEqual(Path(out["work_dir"]).parent, Path(td) / "article_archive")

    def test_ingest_images_transcribes_assembles_and_writes(self):
        with tempfile.TemporaryDirectory() as td:
            args = argparse.Namespace(url=URL, fetch="ssh:test", gate="local",
                                      verify_wait=-1, work=td, image_fetch="ssh:images")
            result = {**a.xhs_content(page(), URL), "via": "ssh:test"}
            image = b"\x89PNG\r\n\x1a\nimage"
            stored = {}

            def create(spec, req, timeout=1800):
                if req["op"] == "lookup":
                    return {"ok": True, "hits": []}
                stored[req["path"]] = req["content"]
                return {"ok": True, "status": "created"}

            with patch.object(a, "attempt", return_value=result), patch.object(a, "remote_os", return_value="posix"), patch.object(a.subprocess, "run", return_value=argparse.Namespace(returncode=0, stdout=image)), patch.object(a, "transcribe_image", side_effect=["Page 1", "Page 2"]), patch.object(a, "gate_call", side_effect=create):
                out = a.cmd_ingest(args)
            self.assertEqual(out["status"], "written")
            self.assertEqual(len(stored), 2)
            raw = stored[out["raw_path"]]
            self.assertLess(raw.index("Page 1"), raw.index("Page 2"))
            self.assertEqual((Path(td) / "images/002.img").read_bytes(), image)
            self.assertEqual((Path(td) / "pages/002.md").read_text(encoding="utf-8").strip(), "Page 2")
            self.assertEqual(self.review_mock.call_count, 1)
            self.assertEqual(out["review_version"], a.REVIEW_VERSION)

    def test_ocr_failure_enters_review_and_resume_keeps_completed_work(self):
        with tempfile.TemporaryDirectory() as td:
            work = Path(td)
            source = {**a.xhs_content(page(), URL), "via": "ssh:test"}
            (work / "source.json").write_text(json.dumps(source), encoding="utf-8")
            (work / "images").mkdir()
            for item in source["images"]:
                (work / item["file"]).write_bytes(b"image")
            args = argparse.Namespace(work_dir=td, gate="local", image_fetch=None, draft_only=True)
            self.review_mock.side_effect = a.Fail(1, {"status": "review_failed"})
            with patch.object(a, "transcribe_image", side_effect=["First", a.Fail(1, {"status": "transcription_failed"})]), patch.object(a, "cmd_write") as write:
                with self.assertRaises(a.Fail) as failed:
                    a.cmd_resume(args)
                self.assertEqual(failed.exception.payload["pages"], [1, 2])
                self.assertFalse((work / "meta.json").exists())
                write.assert_not_called()
            self.review_mock.side_effect = review_result
            with patch.object(a, "transcribe_image", side_effect=AssertionError("keep OCR success/failure evidence")), patch.object(a, "attempt", side_effect=AssertionError("must not fetch")):
                self.assertEqual(a.cmd_resume(args)["status"], "drafted")
            self.assertEqual((work / "pages/001.md").read_text(encoding="utf-8"), "First\n")
            self.assertEqual((work / "reviewed/002.md").read_text(encoding="utf-8"), "Repaired 2\n")

    def test_resume_existing_draft_preserves_exact_bytes_for_partial_write(self):
        with tempfile.TemporaryDirectory() as td:
            work = Path(td)
            meta = a.xhs_content(page(images=0), URL)["meta"]
            draft = a.build_drafts(meta, "Body")
            for name in ("raw", "ref"):
                (work / f"{name}.md").write_text(draft[name], encoding="utf-8")
            (work / "meta.json").write_text(json.dumps({**meta, "raw_path": draft["raw_path"], "ref_path": draft["ref_path"]}), encoding="utf-8")
            args = argparse.Namespace(work_dir=td, gate="local", draft_only=False)
            with patch.object(a, "cmd_assemble", side_effect=AssertionError("must preserve draft")), patch.object(a, "gate_call", return_value={"ok": True, "status": "existed"}) as gate:
                self.assertEqual(a.cmd_resume(args)["status"], "written")
                self.assertEqual(gate.call_args_list[0].args[1]["content"], draft["raw"])

    def test_manual_pause_is_explicit_and_draft_only_does_not_write(self):
        with tempfile.TemporaryDirectory() as td:
            args = argparse.Namespace(work_dir=td, gate="local", manual_transcription=True, draft_only=False, image_fetch=None)
            with patch.object(a, "cmd_fetch", return_value={"status": "needs_transcription", "work_dir": td}), patch.object(a, "cmd_images"), patch.object(a, "cmd_transcribe") as model, patch.object(a, "cmd_write") as write:
                self.assertEqual(a.cmd_ingest(args)["status"], "needs_transcription")
                model.assert_not_called()
                write.assert_not_called()
            args.manual_transcription = False
            args.draft_only = True
            with patch.object(a, "cmd_fetch", return_value={"status": "drafted", "work_dir": td}), patch.object(a, "validate") as validate, patch.object(a, "cmd_write") as write:
                self.assertEqual(a.cmd_ingest(args)["status"], "drafted")
                validate.assert_called_once_with(Path(td))
                write.assert_not_called()

    def test_ocr_keeps_recognition_evidence_without_launching_processes(self):
        with tempfile.TemporaryDirectory() as td:
            image = Path(td) / "images/001.img"
            image.parent.mkdir()
            image.write_bytes(b"image")
            result = argparse.Namespace(txts=["原文 OCR 123", "下一行"], scores=[0.99, 0.97], boxes=None)
            with patch.object(a, "get_ocr", return_value=lambda path: result), patch.object(a.subprocess, "Popen", side_effect=AssertionError("no agent/process")):
                self.assertEqual(a.transcribe_image(image), "原文 OCR 123\n下一行")
            evidence = json.loads((Path(td) / "transcription/001.json").read_text(encoding="utf-8"))
            self.assertEqual(evidence["engine"], "rapidocr")
            self.assertEqual(evidence["low_confidence_lines"], [])

    def test_ocr_empty_low_confidence_and_corrupt_image_stop_with_diagnostics(self):
        with tempfile.TemporaryDirectory() as td:
            image = Path(td) / "images/001.img"
            image.parent.mkdir()
            image.write_bytes(b"image")
            for lines, scores in [([], []), (["uncertain"], [0.2]), (["∑ x_i"], [0.99])]:
                result = argparse.Namespace(txts=lines, scores=scores, boxes=None)
                with patch.object(a, "get_ocr", return_value=lambda path: result):
                    with self.assertRaises(a.Fail) as failed:
                        a.transcribe_image(image)
                self.assertEqual(failed.exception.payload["status"], "transcription_failed")
                self.assertTrue((Path(td) / "transcription/001.json").is_file())
            with patch.object(a, "get_ocr", side_effect=ValueError("bad image")):
                with self.assertRaises(a.Fail) as failed:
                    a.transcribe_image(image)
            self.assertIn("bad image", failed.exception.payload["detail"])

    def test_ocr_override_rejects_commands_and_missing_executables(self):
        for value in ("python --model chat", "missing-python"):
            with patch.dict(os.environ, {"ARTICLE_INGEST_OCR_PYTHON": value}):
                with self.assertRaises(a.Fail) as failed:
                    a.ocr_python()
            self.assertEqual(failed.exception.payload["status"], "ocr_missing")

    def test_ocr_worker_relays_page_failure_with_one_python_call(self):
        with tempfile.TemporaryDirectory() as td:
            work = Path(td)
            (work / "source.json").write_text(json.dumps({"images": [{"page": 7}]}), encoding="utf-8")
            payload = {"ok": False, "status": "transcription_failed", "page": 7, "work_dir": td}
            with patch.object(a, "ocr_python", return_value=str(work / "python.exe")), patch.object(a.subprocess, "run", return_value=argparse.Namespace(returncode=1, stdout=json.dumps(payload).encode())) as run:
                with self.assertRaises(a.Fail) as failed:
                    a.cmd_transcribe(argparse.Namespace(work_dir=td))
            self.assertEqual(failed.exception.payload["page"], 7)
            self.assertEqual(run.call_count, 1)
            self.assertEqual(run.call_args.args[0][1], "-B")
            self.assertEqual(run.call_args.args[0][-2], "transcribe")

    def test_saved_pages_need_no_ocr_installation(self):
        with tempfile.TemporaryDirectory() as td:
            work = Path(td)
            (work / "source.json").write_text(json.dumps({"images": [{"page": 1}]}), encoding="utf-8")
            (work / "pages").mkdir()
            (work / "pages/001.md").write_text("manually repaired text", encoding="utf-8")
            with patch.object(a, "ocr_python", side_effect=AssertionError("do not require OCR for saved pages")):
                self.assertEqual(a.cmd_transcribe(argparse.Namespace(work_dir=td))["status"], "transcribed")

    def test_ingest_download_failure_preserves_resume_location(self):
        with tempfile.TemporaryDirectory() as td:
            args = argparse.Namespace(url=URL, fetch="ssh:test", gate="local",
                                      verify_wait=-1, work=td, image_fetch=None)
            with patch.object(a, "lookup", return_value=[]), \
                    patch.object(a, "attempt", return_value={**a.xhs_content(page(), URL), "via": "ssh:test"}), \
                    patch.object(a, "cmd_images", side_effect=a.Fail(1, {"status": "image_failed", "page": 2})):
                with self.assertRaises(a.Fail) as failed:
                    a.cmd_ingest(args)
            self.assertEqual(failed.exception.payload["work_dir"], td)
            self.assertEqual(failed.exception.payload["page"], 2)
            self.assertTrue((Path(td) / "source.json").is_file())

    def test_ingest_partial_write_resumes_without_fetching_again(self):
        with tempfile.TemporaryDirectory() as td:
            args = argparse.Namespace(url=URL, fetch="ssh:test", gate="local",
                                      verify_wait=-1, work=td, image_fetch=None)
            result = {**a.xhs_content(page(images=0), URL), "via": "ssh:test"}
            stored = {}
            fail_ref = True

            def create(spec, req, timeout=1800):
                if req["op"] == "lookup":
                    return {"ok": True, "hits": list(stored)}
                if req["path"].startswith("2-Zettelkasten") and fail_ref:
                    return {"ok": False, "status": "unreachable"}
                existed = req["path"] in stored
                stored[req["path"]] = req["content"]
                return {"ok": True, "status": "existed" if existed else "created"}

            with patch.object(a, "attempt", return_value=result) as fetch, patch.object(a, "gate_call", side_effect=create):
                with self.assertRaises(a.Fail) as failed:
                    a.cmd_ingest(args)
                self.assertEqual(failed.exception.code, 2)
                self.assertEqual(failed.exception.payload["work_dir"], td)
                self.assertEqual(len(stored), 1)
                fail_ref = False
                with patch.object(a, "lookup", side_effect=AssertionError("resume must not repeat lookup")):
                    out = a.cmd_resume(argparse.Namespace(work_dir=td, gate="local"))
                fetch.assert_called_once()
            self.assertEqual(out["results"]["raw"]["status"], "existed")
            self.assertEqual(out["results"]["ref"]["status"], "created")

    def test_image_content_bypasses_defuddle_even_with_long_caption(self):
        with patch.object(a, "defuddle", side_effect=AssertionError("must not convert image note")):
            r = a.process({"http": 200, "html": page(desc="说明" * 300), "final_url": URL}, URL)
        self.assertEqual(r["kind"], "xhs")
        self.assertEqual([p["page"] for p in r["images"]], [1, 2])
        self.assertEqual(r["meta"]["published"], 1792071968)

    def test_undefined_inside_text_and_desktop_image_variant(self):
        r = a.xhs_content(page(imageList=[{"urlDefault": "https://example.com/full.jpg"}]), URL)
        self.assertEqual(r["body"], "undefined 正文")
        self.assertEqual(r["images"][0]["url"], "https://example.com/full.jpg")

    def test_identity_and_old_archive_note_id(self):
        self.assertEqual(a.url_keys(URL + "?xsec_token=a"), a.url_keys(URL.replace("explore", "discovery/item")))
        urls = a.note_urls('---\nsource: "https://xhslink.cn/o/old"\nsource_note_id: "' + ID + '"\n---')
        self.assertIn("xhs:" + ID, {k for u in urls for k in a.url_keys(u)})

    def test_old_url_index_rebuilt_once_for_existing_image_archive(self):
        class Gate:
            reads = 0

            def list_notes(self, folder, query):
                paths = ["_raw/old.md"] if folder == "_raw" else []
                return {"ok": True, "total": len(paths)}, paths

            def read(self, path):
                self.reads += 1
                return {"ok": True}, '---\nsource: "https://xhslink.cn/o/old"\nsource_note_id: "' + ID + '"\n---'

        with tempfile.TemporaryDirectory() as td, patch.object(a, "CACHE", Path(td)):
            (Path(td) / "vault_url_index.json").write_text(json.dumps({"_raw/old.md": ["url:xhslink.cn/o/old"]}), encoding="utf-8")
            gate = Gate()
            for _ in range(2):
                self.assertEqual(a.gate_lookup(gate, a.url_keys(URL))["hits"], ["_raw/old.md"])
            self.assertEqual(gate.reads, 1)

    def test_login_wrong_identity_and_video(self):
        self.assertEqual(a.xhs_content("请登录", URL)["kind"], "login_required")
        self.assertEqual(a.xhs_content(page(), URL[:-1] + "9")["kind"], "source_unavailable")
        self.assertEqual(a.xhs_content(page(type="video"), URL)["kind"], "unsupported_content")

    def test_short_text_note_and_unknown_date(self):
        r = a.xhs_content(page(images=0, time=0), URL)
        drafts = a.build_drafts(r["meta"], r["body"])
        self.assertEqual(r["images"], [])
        self.assertIn("published: null", drafts["raw"])
        self.assertIn("publication date unknown", drafts["ref"])

    def test_different_share_link_lookup_after_fetch(self):
        args = argparse.Namespace(url="https://xhslink.cn/o/new", fetch="ssh:test", gate="local",
                                  no_lookup=False, verify_wait=-1, work=None)
        r = a.xhs_content(page(), URL)
        with patch.object(a, "lookup", side_effect=[[], ["_raw/existing.md"]]), patch.object(a, "attempt", return_value=r):
            out = a.cmd_fetch(args)
        self.assertEqual(out["status"], "exists")

    def test_fetch_images_pauses_before_drafting_and_preserves_work(self):
        with tempfile.TemporaryDirectory() as td:
            args = argparse.Namespace(url=URL, fetch="ssh:test", no_lookup=True, verify_wait=-1, work=td)
            result = {**a.xhs_content(page(), URL), "via": "ssh:test"}
            with patch.object(a, "attempt", return_value=result):
                self.assertEqual(a.cmd_fetch(args)["status"], "needs_transcription")
                self.assertFalse((Path(td) / "raw.md").exists())
                self.assertFalse((Path(td) / "meta.json").exists())
                with self.assertRaises(a.Fail) as failed:
                    a.cmd_fetch(args)
                self.assertEqual(failed.exception.payload["status"], "work_in_use")

    def test_assemble_missing_page_then_valid_write_and_repeat(self):
        with tempfile.TemporaryDirectory() as td:
            work = Path(td)
            source = a.xhs_content(page(), URL)
            (work / "source.json").write_text(json.dumps(source), encoding="utf-8")
            args = argparse.Namespace(work_dir=td, gate="local")
            with self.assertRaises(a.Fail) as failed:
                a.cmd_assemble(args)
            self.assertEqual(failed.exception.payload["page"], 1)
            with self.assertRaises(a.Fail):
                a.validate(work)
            (work / "images").mkdir()
            (work / "pages").mkdir()
            for n in (1, 2):
                (work / f"images/{n:03d}.img").write_bytes(b"image")
                (work / f"pages/{n:03d}.md").write_text(f"Page {n}", encoding="utf-8")
            with self.assertRaises(a.Fail) as failed:
                a.cmd_assemble(args)
            self.assertEqual(failed.exception.payload["pages"], [1, 2])
            a.cmd_review(args)
            self.assertEqual(a.cmd_assemble(args)["status"], "drafted")
            info, raw, ref = a.validate(work)
            self.assertLess(raw.index("Page 1"), raw.index("Page 2"))
            self.assertIn("source page 2", raw)
            self.assertIn(info["raw_path"][:-3], ref)
            stored = {}

            def create(spec, req, timeout):
                if req["path"] in stored:
                    return {"ok": stored[req["path"]] == req["content"], "status": "existed" if stored[req["path"]] == req["content"] else "conflict"}
                stored[req["path"]] = req["content"]
                return {"ok": True, "status": "created"}

            with patch.object(a, "gate_call", side_effect=create):
                self.assertEqual(a.cmd_write(args)["results"]["raw"]["status"], "created")
                self.assertEqual(a.cmd_write(args)["results"]["raw"]["status"], "existed")
                self.assertEqual(len(stored), 2)
                stored[info["raw_path"]] = "a different existing note"
                with self.assertRaises(a.Fail) as conflict:
                    a.cmd_write(args)
                self.assertEqual(conflict.exception.payload["status"], "conflict")

    def test_download_rejects_login_html(self):
        with tempfile.TemporaryDirectory() as td:
            source = a.xhs_content(page(), URL)
            source["via"] = "ssh:test"
            (Path(td) / "source.json").write_text(json.dumps(source), encoding="utf-8")
            with patch.object(a, "remote_os", return_value="posix"), patch.object(a.subprocess, "run", return_value=argparse.Namespace(returncode=0, stdout=b"<html>login</html>")):
                with self.assertRaises(a.Fail) as failed:
                    a.cmd_images(argparse.Namespace(work_dir=td, fetch=None))
            self.assertEqual(failed.exception.payload["status"], "image_failed")

    def prepare_review(self, work, count=2):
        source = {**a.xhs_content(page(images=count), URL), "via": "ssh:test"}
        a.save_json(work / "source.json", source)
        (work / "images").mkdir()
        (work / "pages").mkdir()
        for n in range(1, count + 1):
            (work / f"images/{n:03d}.img").write_bytes(b"image")
            (work / f"pages/{n:03d}.md").write_text(f"OCR {n}", encoding="utf-8")
        return argparse.Namespace(work_dir=str(work), gate="isolated", draft_only=False)

    def test_review_repairs_markdown_and_cross_page_prose_then_partial_write_is_exact(self):
        with tempfile.TemporaryDirectory() as td:
            work = Path(td)
            args = self.prepare_review(work)
            self.review_mock.side_effect = lambda *args: {"pages": [
                {"page": 1, "text": "## 标题\n\n| A | B |\n|---|---|\n| 1 | ↑ |\n\n跨页", "unreadable": False, "join_previous": False, "join_separator": "", "changes": ["修正高置信箭头错字"]},
                {"page": 2, "text": "接续。\n\n$$x=\\frac{1}{2}$$", "unreadable": False, "join_previous": True, "join_separator": "", "changes": []}]}
            a.cmd_review(args)
            a.cmd_assemble(args)
            original = (work / "raw.md").read_bytes()
            self.assertIn("跨页<!-- source page 2 -->接续", original.decode())
            self.assertIn("| 1 | ↑ |", original.decode())
            self.assertEqual((work / "pages/001.md").read_text(), "OCR 1")
            stored = {}
            fail_ref = True

            def gate(spec, req, timeout):
                if req["path"].startswith("2-") and fail_ref:
                    return {"ok": False, "status": "unreachable"}
                previous = stored.setdefault(req["path"], req["content"])
                return {"ok": previous == req["content"], "status": "existed"}

            with patch.object(a, "gate_call", side_effect=gate):
                with self.assertRaises(a.Fail):
                    a.cmd_write(args)
                fail_ref = False
                with patch.object(a, "cmd_review", side_effect=AssertionError("no repeat review")), patch.object(a, "cmd_assemble", side_effect=AssertionError("no regeneration")):
                    self.assertEqual(a.cmd_resume(args)["status"], "written")
            self.assertEqual((work / "raw.md").read_bytes(), original)
            self.assertEqual(len(stored), 2)

    def test_review_rejects_missing_duplicate_empty_unreadable_and_keeps_good_pages(self):
        bad_rows = [[], [{"page": 1}, {"page": 1}],
                    [{"page": n, "text": "", "unreadable": False, "join_previous": False, "join_separator": "", "changes": []} for n in (1, 2)],
                    [{"page": n, "text": "Text", "unreadable": n == 2, "join_previous": False, "join_separator": "", "changes": []} for n in (1, 2)]]
        for rows in bad_rows:
            with self.subTest(rows=rows), tempfile.TemporaryDirectory() as td:
                args = self.prepare_review(Path(td))
                self.review_mock.side_effect = lambda *args: {"pages": rows}
                with self.assertRaises(a.Fail) as failed:
                    a.cmd_review(args)
                self.assertEqual(failed.exception.payload["status"], "review_failed")
                with self.assertRaises(a.Fail):
                    a.cmd_assemble(args)
                self.assertFalse((Path(td) / "meta.json").exists())
                if len(rows) == 2 and rows[-1].get("unreadable"):
                    self.review_mock.side_effect = review_result
                    a.cmd_review(args)
                    self.assertEqual([e["page"] for e in self.review_mock.call_args.args[0]], [2])

    def test_review_resume_batches_and_forced_failure_invalidates_previous_pass(self):
        with tempfile.TemporaryDirectory() as td:
            args = self.prepare_review(Path(td), 8)
            def review(entries, context, record):
                if entries[0]["page"] == 7:
                    raise a.Fail(1, {"status": "review_failed"})
                return review_result(entries, context, record)
            self.review_mock.side_effect = review
            with self.assertRaises(a.Fail):
                a.cmd_review(args)
            self.review_mock.side_effect = review_result
            a.cmd_review(args)
            self.assertEqual([e["page"] for e in self.review_mock.call_args.args[0]], [7, 8])
            self.assertEqual(self.review_mock.call_args.args[1]["page"], 6)
            args.repair_pages = [2]
            self.review_mock.side_effect = a.Fail(1, {"status": "review_failed"})
            with self.assertRaises(a.Fail):
                a.cmd_review(args)
            with self.assertRaises(a.Fail) as failed:
                a.cmd_assemble(args)
            self.assertEqual(failed.exception.payload["pages"], [2])

    def test_image_ocr_reviewed_and_raw_changes_invalidate_quality_evidence(self):
        for target in ("images/001.img", "pages/001.md", "reviewed/001.md", "raw.md"):
            with self.subTest(target=target), tempfile.TemporaryDirectory() as td:
                work = Path(td)
                args = self.prepare_review(work)
                a.cmd_review(args)
                a.cmd_assemble(args)
                (work / target).write_text("changed", encoding="utf-8")
                with patch.object(a, "gate_call") as gate, self.assertRaises(a.Fail):
                    a.cmd_write(args)
                gate.assert_not_called()

    def test_legacy_image_draft_is_preserved_and_cannot_bypass_review(self):
        with tempfile.TemporaryDirectory() as td:
            work = Path(td)
            args = self.prepare_review(work)
            source = a.read_json(work / "source.json")
            draft = a.build_drafts({**source["meta"], "image_count": 2}, "old OCR")
            a.save_json(work / "meta.json", {**source["meta"], "image_count": 2,
                                           "raw_path": draft["raw_path"], "ref_path": draft["ref_path"]})
            for name in ("raw", "ref"):
                (work / f"{name}.md").write_text(draft[name], encoding="utf-8")
            original = (work / "raw.md").read_bytes()
            for command in (a.cmd_resume, a.cmd_write, a.cmd_review, a.cmd_assemble):
                with self.assertRaises(a.Fail):
                    command(args)
            self.assertEqual((work / "raw.md").read_bytes(), original)
            self.review_mock.assert_not_called()

    def test_fixed_layout_signals_do_not_treat_confidence_as_completeness(self):
        boxes = [[[x, y], [x + 20, y], [x + 20, y + 10], [x, y + 10]] for y in (0, 30) for x in (0, 60)]
        self.assertIn("table_or_columns", a.review_reasons(["甲", "乙", "丙", "丁"], [0.99] * 4, boxes))
        self.assertIn("formula", a.review_reasons(["∑ x"], [0.99], []))

    def test_cross_page_english_word_and_word_boundary_use_explicit_separator(self):
        for previous, following, separator, expected in (("con", "tinuous", "", "continuous"), ("two", "words", " ", "two words")):
            with self.subTest(expected=expected), tempfile.TemporaryDirectory() as td:
                work = Path(td)
                args = self.prepare_review(work)
                self.review_mock.side_effect = lambda *args: {"pages": [
                    {"page": n, "text": text, "unreadable": False, "join_previous": n == 2,
                     "join_separator": separator if n == 2 else "", "changes": []}
                    for n, text in ((1, previous), (2, following))]}
                a.cmd_review(args)
                body = a.reviewed_body(work, a.read_json(work / "source.json"))
                self.assertIn(expected, body.replace("<!-- source page 2 -->", ""))

    def test_review_transport_nonzero_and_invalid_json_do_not_produce_passed_pages(self):
        import io
        for exit_code, output in ((1, None), (0, "not json")):
            with self.subTest(exit_code=exit_code), tempfile.TemporaryDirectory() as td:
                work = Path(td)
                args = self.prepare_review(work)
                class Process:
                    pid = 123
                    stdin = io.BytesIO()
                    def wait(self, timeout):
                        if output is not None:
                            next(work.glob("review/batch_*" )).joinpath("output.json").write_text(output)
                        return exit_code
                self.review_mock.side_effect = REAL_REVIEW_BATCH
                with patch.object(a, "find_review_codex", return_value="codex"), patch.object(a.subprocess, "Popen", return_value=Process()):
                    with self.assertRaises(a.Fail) as failed:
                        a.cmd_review(args)
                self.assertEqual(failed.exception.payload["status"], "review_failed")
                self.assertFalse((work / "review/001.json").exists())
                attempt = a.read_json(next(work.glob("review/batch_*/attempt.json")))
                self.assertEqual(attempt["model_calls"], 1)
                self.assertEqual(attempt["status"], "failed")

    def test_review_transport_uses_one_structured_batch_and_retains_actual_invocation(self):
        import io
        with tempfile.TemporaryDirectory() as td:
            record = Path(td) / "call"
            entries = [{"page": n, "image": str(Path(td) / f"{n}.png"), "ocr": "text", "reasons": []} for n in (1, 2)]
            class Process:
                pid = 123
                stdin = io.BytesIO()
                def wait(self, timeout):
                    a.save_json(record / "output.json", review_result(entries, None, record))
                    return 0
            with patch.object(a, "find_review_codex", return_value="codex"), patch.object(a.subprocess, "Popen", return_value=Process()) as popen:
                result = REAL_REVIEW_BATCH(entries, None, record)
            command = popen.call_args.args[0]
            self.assertEqual(command.count("--image"), 2)
            self.assertIn("--ignore-user-config", command)
            self.assertIn("features.shell_tool=false", command)
            self.assertEqual(len(result["pages"]), 2)
            self.assertTrue((record / "invocation.json").is_file())
            self.assertTrue((record / "prompt.txt").is_file())

    def test_wechat_existing_paths(self):
        html = '<div id="js_content"></div><meta property="og:title" content="Title">'
        url = "https://mp.weixin.qq.com/s/abcdefgh"
        with patch.object(a, "defuddle", return_value="正文" * 200):
            r = a.process({"http": 200, "html": html}, url)
        self.assertEqual(r["kind"], "article")
        self.assertEqual(r["chars"], 400)
        deleted = a.process({"http": 200, "html": "该内容已被发布者删除"}, url)
        self.assertEqual(deleted["kind"], "deleted")
        self.assertIn("wx:s:abcdefgh", a.url_keys(url))

    def test_defuddle_without_content_is_thin_but_real_errors_raise(self):
        url, shell = "https://example.com/share/1", {"http": 200, "html": "<div id=root></div>"}

        def failed_run(err):
            return argparse.Namespace(returncode=1, stdout=b"", stderr=err)

        with patch.object(a, "find_npx", return_value="/bin/npx"), patch.object(a.subprocess, "run") as run:
            run.return_value = failed_run(b"Error: No content could be extracted from page.html\n")
            r = a.process(shell, url)
            self.assertEqual(r["kind"], "thin")
            self.assertIn("JS-rendered or login wall", r["reason"])
            wechat = a.process({"http": 200, "html": '<div id="js_content"></div>msg_title'}, "https://mp.weixin.qq.com/s/abcdefgh")
            self.assertEqual(wechat["kind"], "empty_body")
            run.return_value = failed_run(b"Error: ENOENT: no such file or directory")
            with self.assertRaises(a.Fail) as failed:
                a.process(shell, url)
            self.assertEqual(failed.exception.payload["status"], "convert_failed")
        with patch.object(a, "find_npx", return_value=None), self.assertRaises(a.Fail) as failed:
            a.process(shell, url)
        self.assertEqual(failed.exception.payload["status"], "node_missing")

    def test_redirect_to_login_page_is_named(self):
        url = "https://example.com/share/1"
        for path in ("/login?url=%2Fshare%2F1", "/users/sign_in", "/SignIn.aspx", "/login/"):
            final = "https://example.com" + path
            with patch.object(a, "defuddle", side_effect=AssertionError("must not convert a login page")):
                r = a.process({"http": 200, "html": "用户协议" * 200, "final_url": final}, url)
            self.assertEqual(r["kind"], "thin")
            self.assertIn("重定向到登录页", r["reason"])
            self.assertIn(final, r["reason"])
        for start, final in ((url, "https://example.com/blog/login-tips"), (url, url + "?next=/login"),
                             ("https://example.com/login", "https://example.com/login/")):
            self.assertEqual(a.classify({"http": 200, "html": "x", "final_url": final}, start)[0], "page")
        xhs = a.process({"http": 200, "html": "登录", "final_url": "https://www.xiaohongshu.com/login"}, URL)
        self.assertEqual(xhs["kind"], "login_required")

    def test_thin_tries_every_route_and_keeps_each_attempt(self):
        wall = {"kind": "thin", "reason": "重定向到登录页"}
        down = {"kind": "network", "reason": "down"}
        args = argparse.Namespace(url="https://example.com/share/1", fetch="ssh:one,ssh:two", no_lookup=True,
                                  verify_wait=0, work=None, gate=None)
        for results in ([wall, wall], [wall, down], [down, wall]):
            routes = [{"via": v, **r} for v, r in zip(("ssh:one", "ssh:two"), results)]
            with patch.object(a, "attempt", side_effect=routes), self.assertRaises(a.Fail) as failed:
                a.cmd_fetch(args)
            out = failed.exception.payload
            self.assertEqual((failed.exception.code, out["status"], out["reason"], out["detail"]),
                             (1, "unfetchable", "thin", "重定向到登录页"))
            self.assertEqual([(t["via"], t["kind"]) for t in out["attempts"]],
                             [("ssh:one", results[0]["kind"]), ("ssh:two", results[1]["kind"])])

    def test_find_winexec_lookup_order_and_missing_error(self):
        with tempfile.TemporaryDirectory() as td:
            home = Path(td)
            fixed = home / ".taskboard/data/bin" / ("winexec.exe" if os.name == "nt" else "winexec")
            fixed.parent.mkdir(parents=True)
            fixed.write_text("stub", encoding="utf-8")
            override = home / "custom_winexec.exe"
            override.write_text("stub", encoding="utf-8")
            with patch.object(a.Path, "home", return_value=home), patch.dict(os.environ, {"ARTICLE_INGEST_WINEXEC": str(override)}):
                self.assertEqual(a.find_winexec(), str(override))
            with patch.dict(os.environ, {"ARTICLE_INGEST_WINEXEC": "relative/winexec.exe"}):
                with self.assertRaises(a.Fail) as failed:
                    a.find_winexec()
            self.assertEqual(failed.exception.code, 3)
            self.assertEqual(failed.exception.payload["status"], "winexec_missing")
            with patch.object(a.Path, "home", return_value=home), patch.dict(os.environ), patch.object(a.shutil, "which", return_value="/path/winexec"):
                os.environ.pop("ARTICLE_INGEST_WINEXEC", None)
                self.assertEqual(a.find_winexec(), "/path/winexec")
            with patch.object(a.Path, "home", return_value=home), patch.dict(os.environ), patch.object(a.shutil, "which", return_value=None):
                os.environ.pop("ARTICLE_INGEST_WINEXEC", None)
                self.assertEqual(a.find_winexec(), str(fixed))
            fixed.unlink()
            with patch.object(a.Path, "home", return_value=home), patch.dict(os.environ), patch.object(a.shutil, "which", return_value=None):
                os.environ.pop("ARTICLE_INGEST_WINEXEC", None)
                self.assertIsNone(a.find_winexec())
                with self.assertRaises(a.Fail) as failed:
                    a.require_winexec()
            self.assertEqual(failed.exception.code, 3)
            self.assertEqual(failed.exception.payload["status"], "winexec_missing")

    def test_remote_os_probes_windows_via_winexec_without_bare_ssh(self):
        a._remote_os.clear()
        calls = []

        def fake_run(cmd, **kwargs):
            calls.append(cmd)
            if cmd[0] == "/bin/winexec":
                return argparse.Namespace(returncode=0, stdout=b"Windows_NT\r\n", stderr=b"")
            raise AssertionError(f"must not call bare ssh for Windows host: {cmd}")

        with patch.object(a, "find_winexec", return_value="/bin/winexec"), patch.object(a.subprocess, "run", side_effect=fake_run):
            self.assertEqual(a.remote_os("winhost"), "windows")
        self.assertEqual(len(calls), 1)
        self.assertEqual(calls[0][:2], ["/bin/winexec", "winhost"])

    def test_remote_os_confirms_linux_and_short_circuits_unreachable(self):
        a._remote_os.clear()
        calls = []

        def fake_run(cmd, **kwargs):
            calls.append(cmd)
            if cmd[0] == "/bin/winexec" and cmd[1] == "linuxhost":
                return argparse.Namespace(returncode=255, stdout=b"", stderr="bash: powershell: command not found\nwinexec: 连不上 linuxhost（SSH 退出码 127）".encode("utf-8"))
            if cmd[0] == "sftp" and cmd[-1] == "linuxhost":
                self.assertEqual(kwargs["input"], b"get /proc/sys/kernel/ostype ostype\n")
                (Path(kwargs["cwd"]) / "ostype").write_bytes(b"Linux\n")
                return argparse.Namespace(returncode=0, stdout=b"", stderr=b"")
            if cmd[0] == "/bin/winexec" and cmd[1] == "downhost":
                return argparse.Namespace(returncode=255, stdout=b"", stderr="winexec: 连不上 downhost（SSH 退出码 255）".encode("utf-8"))
            raise AssertionError(f"unexpected command: {cmd}")

        with patch.object(a, "find_winexec", return_value="/bin/winexec"), patch.object(a.subprocess, "run", side_effect=fake_run):
            self.assertEqual(a.remote_os("linuxhost"), "posix")
            self.assertEqual(a.remote_os("downhost"), "down")
        self.assertEqual([c[0] for c in calls], ["/bin/winexec", "sftp", "/bin/winexec"])

    def test_cold_fetchers_never_run_ssh_on_missing_or_broken_winexec(self):
        for tool, probe, status in (
            (None, None, "winexec_missing"),
            ("winexec", OSError("cannot start"), "winexec_probe_failed"),
            ("winexec", argparse.Namespace(returncode=1, stdout=b"", stderr=b"denied"), "winexec_probe_failed"),
            ("winexec", argparse.Namespace(returncode=0, stdout=b"", stderr=b""), "winexec_probe_failed"),
            ("winexec", argparse.Namespace(returncode=255, stdout=b"", stderr=b"SSH exit code 127"), "winexec_probe_failed"),
        ):
            def run(cmd, **kwargs):
                if cmd[0] == "winexec":
                    if isinstance(probe, Exception):
                        raise probe
                    return probe
                if cmd[0] == "sftp":
                    return argparse.Namespace(returncode=1, stdout=b"", stderr=b"No such file")
                self.fail(f"unexpected command on an unidentified host: {cmd}")

            for entry in ("page", "images", "doctor"):
                with self.subTest(entry=entry, probe=probe), tempfile.TemporaryDirectory() as td, \
                        patch.dict(a._remote_os, clear=True), patch.object(a, "find_winexec", return_value=tool), \
                        patch.object(a.subprocess, "run", side_effect=run) as proc, \
                        patch.object(a, "find_npx", return_value="npx"), patch.dict(os.environ, ARTICLE_INGEST_GATE=""):
                    spec = "ssh:fresh-alias"
                    args = argparse.Namespace(work_dir=td, fetch=spec)
                    if entry == "doctor":
                        result = a.cmd_doctor(args)
                        self.assertFalse(result["ok"])
                        self.assertEqual(result["status"], "degraded")
                        self.assertIn("winexec", result["checks"][spec])
                        self.assertIn("No such file", result["check_details"][spec])
                    else:
                        with self.assertRaises(a.Fail) as failed:
                            if entry == "page":
                                a.attempt(spec, URL)
                            else:
                                a.save_json(Path(td) / "source.json", a.xhs_content(page(images=1), URL))
                                a.cmd_images(args)
                        self.assertEqual(failed.exception.code, 3)
                        self.assertEqual(failed.exception.payload["status"], status)
                        self.assertIn("winexec", failed.exception.payload["detail"])
                        self.assertFalse((Path(td) / "images").exists())
                    self.assertNotIn("fresh-alias", a._remote_os)
                    self.assertEqual([c.args[0][0] for c in proc.call_args_list],
                                     ["winexec", "sftp"] if tool else ["sftp"])

    def test_linux_probe_requires_success_and_exact_kernel_type_before_gate_or_fetch(self):
        for rc, data in ((0, None), (0, b""), (0, b"not Linux"), (1, b"Linux\n"),
                         (None, FileNotFoundError("sftp")), (None, a.subprocess.TimeoutExpired("sftp", 40))):
            def run(cmd, **kwargs):
                self.assertEqual(cmd[0], "sftp")
                if isinstance(data, Exception):
                    raise data
                if data is not None:
                    (Path(kwargs["cwd"]) / "ostype").write_bytes(data)
                return argparse.Namespace(returncode=rc, stdout=b"Linux\n", stderr=b"")

            with self.subTest(rc=rc, data=data), patch.dict(a._remote_os, clear=True), \
                    patch.object(a, "find_winexec", return_value=None), patch.object(a.subprocess, "run", side_effect=run):
                gate = a.gate_call("ssh:unknown", {"op": "lookup", "keys": []})
                self.assertEqual(gate["status"], "unreachable")
                with self.assertRaises(a.Fail) as failed:
                    a.attempt("ssh:unknown", URL)
                self.assertEqual(failed.exception.payload["status"], "winexec_missing")
                self.assertNotIn("unknown", a._remote_os)

    def test_winexec_timeout_stops_before_other_transports(self):
        with patch.dict(a._remote_os, clear=True), patch.object(a, "find_winexec", return_value="winexec"), \
                patch.object(a.subprocess, "run", side_effect=a.subprocess.TimeoutExpired("winexec", 40)) as proc:
            self.assertEqual(a.attempt("ssh:offline", URL)["kind"], "network")
            self.assertEqual(a.gate_call("ssh:offline", {"op": "probe"})["status"], "unreachable")
            self.assertEqual([c.args[0][0] for c in proc.call_args_list], ["winexec"])

    def test_linux_without_winexec_uses_ssh_for_proxy_and_images(self):
        image = b"GIF89a-payload"

        def run(cmd, **kwargs):
            if cmd[0] == "sftp":
                self.assertEqual(cmd[-1], "relay")
                (Path(kwargs["cwd"]) / "ostype").write_bytes(b"Linux\n")
                return argparse.Namespace(returncode=0, stdout=b"", stderr=b"")
            self.assertEqual((cmd[0], cmd[-2]), ("ssh", "relay"))
            if cmd[-1].startswith("mkdir -p "):
                return argparse.Namespace(returncode=0)
            if cmd[-1].startswith("python3 "):
                self.assertEqual(json.loads(kwargs["input"]), {"op": "attempt", "url": URL})
                return argparse.Namespace(returncode=0, stdout=b'{"kind":"article","body":"ok"}')
            self.assertTrue(cmd[-1].startswith("curl "))
            return argparse.Namespace(returncode=0, stdout=image)

        with tempfile.TemporaryDirectory() as td, patch.dict(a._remote_os, clear=True), \
                patch.object(a, "_shipped", set()), patch.object(a, "find_winexec", return_value=None), \
                patch.object(a.subprocess, "run", side_effect=run) as proc:
            self.assertEqual(a.attempt("ssh:relay", URL)["body"], "ok")
            a.save_json(Path(td) / "source.json", {**a.xhs_content(page(images=1), URL), "via": "ssh:relay"})
            a.cmd_images(argparse.Namespace(work_dir=td, fetch=None))
            self.assertEqual((Path(td) / "images/001.img").read_bytes(), image)
            self.assertEqual([c.args[0][0] for c in proc.call_args_list], ["sftp", "ssh", "ssh", "ssh"])

    def test_windows_attempt_uses_winexec_and_scp_then_cleans_remote_temp(self):
        a._remote_os.clear()
        html_bytes = "<html><body><div id=\"js_content\">中文正文</div><meta property=\"og:title\" content=\"标题\"></body></html>".encode("utf-8")
        sha = hashlib.sha256(html_bytes).hexdigest()
        remote_tmp = r"C:\Users\demo\AppData\Local\Temp\article_ingest_fake.html"
        calls = []

        def fake_run(cmd, **kwargs):
            calls.append((cmd, kwargs.get("input")))
            if cmd[0] == "/bin/winexec" and kwargs.get("input") == b"Write-Output $env:OS\n":
                return argparse.Namespace(returncode=0, stdout=b"Windows_NT\r\n", stderr=b"")
            if cmd[0] == "/bin/winexec" and len(cmd) > 5:
                return argparse.Namespace(
                    returncode=0,
                    stdout=f"REMOTE_PATH={remote_tmp}\r\n{a.META_MARK} 200 https://mp.weixin.qq.com/s/abcdefgh\r\nREMOTE_SHA256={sha}\r\n".encode("utf-8"),
                    stderr=b"",
                )
            if cmd[0] == "/bin/scp":
                self.assertEqual(cmd[-2], "winhost:C:/Users/demo/AppData/Local/Temp/article_ingest_fake.html")
                Path(cmd[-1]).write_bytes(html_bytes)
                return argparse.Namespace(returncode=0, stdout=b"", stderr=b"")
            if cmd[0] == "/bin/winexec":
                self.assertEqual(cmd[-1], remote_tmp)
                self.assertIn(b"Remove-Item", kwargs.get("input", b""))
                return argparse.Namespace(returncode=0, stdout=b"", stderr=b"")
            raise AssertionError(f"unexpected command: {cmd}")

        with patch.object(a, "find_winexec", return_value="/bin/winexec"), \
                patch.object(a.shutil, "which", side_effect=lambda name: "/bin/scp" if name == "scp" else None), \
                patch.object(a.subprocess, "run", side_effect=fake_run), \
                patch.object(a, "defuddle", return_value="中文正文" * 60):
            res = a.attempt("ssh:winhost", "https://mp.weixin.qq.com/s/abcdefgh")
        self.assertEqual(res["kind"], "article")
        self.assertEqual(res["meta"]["title"], "标题")
        self.assertEqual([c[0][0] for c in calls], ["/bin/winexec", "/bin/winexec", "/bin/scp", "/bin/winexec"])

    def test_windows_attempt_missing_winexec_fails_without_ssh_fallback(self):
        a._remote_os.clear()
        a._remote_os["winhost"] = "windows"
        with patch.object(a, "find_winexec", return_value=None), \
                patch.object(a.subprocess, "run", side_effect=AssertionError("must not fall back to bare ssh")):
            with self.assertRaises(a.Fail) as failed:
                a.attempt("ssh:winhost", "https://example.com/post")
        self.assertEqual(failed.exception.code, 3)
        self.assertEqual(failed.exception.payload["status"], "winexec_missing")

    def test_windows_images_uses_winexec_and_scp_and_cleans_on_mismatch(self):
        a._remote_os.clear()
        a._remote_os["winhost"] = "windows"
        img_bytes = b"\x89PNG\r\n\x1a\n" + b"payload-bytes"
        sha = hashlib.sha256(img_bytes).hexdigest()
        remote_tmp = r"C:\Users\demo\AppData\Local\Temp\article_ingest_img.img"

        with tempfile.TemporaryDirectory() as td:
            source = a.xhs_content(page(images=1), URL)
            source["via"] = "ssh:winhost"
            (Path(td) / "source.json").write_text(json.dumps(source), encoding="utf-8")
            calls = []

            def fake_run(cmd, **kwargs):
                calls.append(cmd)
                if cmd[0] == "/bin/winexec" and len(cmd) > 5:
                    return argparse.Namespace(
                        returncode=0,
                        stdout=f"REMOTE_PATH={remote_tmp}\r\nREMOTE_SHA256={sha}\r\n".encode("utf-8"),
                        stderr=b"",
                    )
                if cmd[0] == "/bin/scp":
                    Path(cmd[-1]).write_bytes(img_bytes)
                    return argparse.Namespace(returncode=0, stdout=b"", stderr=b"")
                if cmd[0] == "/bin/winexec":
                    return argparse.Namespace(returncode=0, stdout=b"", stderr=b"")
                raise AssertionError(f"unexpected command: {cmd}")

            with patch.object(a, "find_winexec", return_value="/bin/winexec"), \
                    patch.object(a.shutil, "which", side_effect=lambda name: "/bin/scp" if name == "scp" else None), \
                    patch.object(a.subprocess, "run", side_effect=fake_run):
                out = a.cmd_images(argparse.Namespace(work_dir=td, fetch=None))
            self.assertEqual(out["status"], "images_ready")
            self.assertEqual((Path(td) / "images/001.img").read_bytes(), img_bytes)
            self.assertEqual([c[0] for c in calls], ["/bin/winexec", "/bin/scp", "/bin/winexec"])

            # Verify remote cleanup still runs when scp payload fails SHA-256 check
            bad_calls = []

            def bad_scp_run(cmd, **kwargs):
                bad_calls.append(cmd)
                if cmd[0] == "/bin/winexec" and len(cmd) > 5:
                    return argparse.Namespace(
                        returncode=0,
                        stdout=f"REMOTE_PATH={remote_tmp}\r\nREMOTE_SHA256={sha}\r\n".encode("utf-8"),
                        stderr=b"",
                    )
                if cmd[0] == "/bin/scp":
                    Path(cmd[-1]).write_bytes(b"corrupted")
                    return argparse.Namespace(returncode=0, stdout=b"", stderr=b"")
                if cmd[0] == "/bin/winexec":
                    return argparse.Namespace(returncode=0, stdout=b"", stderr=b"")
                raise AssertionError(f"unexpected command: {cmd}")

            with patch.object(a, "find_winexec", return_value="/bin/winexec"), \
                    patch.object(a.shutil, "which", side_effect=lambda name: "/bin/scp" if name == "scp" else None), \
                    patch.object(a.subprocess, "run", side_effect=bad_scp_run):
                with self.assertRaises(a.Fail) as failed:
                    a.cmd_images(argparse.Namespace(work_dir=td, fetch=None))
            self.assertEqual(failed.exception.payload["status"], "image_failed")
            self.assertIn("sha256", failed.exception.payload["detail"])
            self.assertEqual([c[0] for c in bad_calls], ["/bin/winexec", "/bin/scp", "/bin/winexec"])


class DraftNamingTests(unittest.TestCase):
    """UTF-8 byte-bounded filenames, readable punctuation and frontmatter title (CLAUDESKILLS-122)."""

    @staticmethod
    def meta(title, account="数字生命卡兹克", link="https://mp.weixin.qq.com/s/naming01", published=1792071968):
        return {"title": title, "account": account, "byline": "", "published": published, "link": link}

    def test_medium_and_longest_vault_titles_stay_complete_without_aliases(self):
        titles = [
            "为什么 3Blue1Brown 的视频让人一眼就懂？浅谈可视化直觉与数学之美",
            "31 岁华人女工程师猝死美国！生前听信 AI 建议停药，父亲：“自从她迷上 ChatGPT，她就不和我们说那么多了”",
            "测试" * 30,  # 60 Chinese chars = exactly 180 UTF-8 bytes
        ]
        for title in titles:
            with self.subTest(title=title):
                draft = a.build_drafts(self.meta(title), "正文")
                raw_name = draft["raw_path"].rsplit("/", 1)[-1]
                ref_name = draft["ref_path"].rsplit("/", 1)[-1]
                self.assertIn(title, ref_name)
                self.assertIn(title, raw_name)
                self.assertLessEqual(len(raw_name.encode("utf-8")), a.MAX_FILENAME_BYTES)
                self.assertLessEqual(len(ref_name.encode("utf-8")), a.MAX_FILENAME_BYTES)
                self.assertIn(f"title: {a.yaml_str(title)}", draft["raw"])
                self.assertIn(f"title: {a.yaml_str(title)}", draft["ref"])
                self.assertNotIn("\naliases:\n", draft["ref"])

    def test_over_180_bytes_truncates_on_utf8_boundary_and_adds_ref_alias(self):
        title = "长标题" * 34  # 102 Chinese chars = 306 UTF-8 bytes
        draft = a.build_drafts(self.meta(title, account="测试号"), "正文")
        ref_name = draft["ref_path"].rsplit("/", 1)[-1]
        raw_name = draft["raw_path"].rsplit("/", 1)[-1]
        self.assertLessEqual(len(ref_name.encode("utf-8")), a.MAX_FILENAME_BYTES)
        self.assertLessEqual(len(raw_name.encode("utf-8")), a.MAX_FILENAME_BYTES)
        ref_title = ref_name[len("REF-"):-len("-测试号.md")]
        raw_title = raw_name[len("测试号-"):-len("-20261015.md")]
        self.assertLessEqual(len(ref_title.encode("utf-8")), a.MAX_TITLE_BYTES)
        self.assertLessEqual(len(raw_title.encode("utf-8")), a.MAX_TITLE_BYTES)
        self.assertTrue(title.startswith(ref_title))
        self.assertTrue(title.startswith(raw_title))
        self.assertEqual(len(ref_title), 60)
        self.assertIn(f"title: {a.yaml_str(title)}", draft["raw"])
        self.assertIn(f"title: {a.yaml_str(title)}", draft["ref"])
        self.assertIn(f"aliases:\n  - {a.yaml_str(title)}\n", draft["ref"])

    def test_long_account_and_astral_chars_still_fit_240_bytes(self):
        title = "🚀" * 50 + "标题" * 40  # 4-byte emoji + 3-byte CJK
        account = "超长公众号名称" * 8
        draft = a.build_drafts(self.meta(title, account=account), "正文")
        for path in (draft["raw_path"], draft["ref_path"]):
            name = path.rsplit("/", 1)[-1]
            encoded = name.encode("utf-8")
            self.assertLessEqual(len(encoded), a.MAX_FILENAME_BYTES)
            self.assertEqual(encoded.decode("utf-8"), name)
        self.assertIn("\naliases:\n  - ", draft["ref"])

    def test_sensitive_chars_cleaned_readable_punctuation_kept_and_yaml_escaped(self):
        title = ' ..《三体》：A\\B/C:D*E?F"G<H>I|J[K]L#M^N\r\nO\tP - .'
        draft = a.build_drafts(self.meta(title), "正文")
        ref_name = draft["ref_path"].rsplit("/", 1)[-1]
        raw_name = draft["raw_path"].rsplit("/", 1)[-1]
        for ch in '\\/:*?"<>|[]#^\r\n\t':
            self.assertNotIn(ch, ref_name)
            self.assertNotIn(ch, raw_name)
        self.assertIn("《三体》：A B C D E F G H I J K L M N O P", ref_name)
        self.assertIn(f"title: {a.yaml_str(title)}", draft["raw"])
        self.assertIn(f"title: {a.yaml_str(title)}", draft["ref"])
        self.assertEqual(a.slug("///???  ..--", 180), "untitled")
        self.assertEqual(a.note_urls(draft["raw"]), ["https://mp.weixin.qq.com/s/naming01"])
        self.assertEqual(a.note_urls(draft["ref"]), ["https://mp.weixin.qq.com/s/naming01"])

    def test_validate_accepts_new_draft_and_rejects_oversized_filename(self):
        meta = self.meta("《深度》：为什么 3Blue1Brown 的可视化方法值得反复看？" * 2)
        draft = a.build_drafts(meta, "正文")
        with tempfile.TemporaryDirectory() as td:
            work = Path(td)
            (work / "raw.md").write_text(draft["raw"], encoding="utf-8")
            (work / "ref.md").write_text(draft["ref"], encoding="utf-8")
            info = {**meta, "raw_path": draft["raw_path"], "ref_path": draft["ref_path"]}
            (work / "meta.json").write_text(json.dumps(info, ensure_ascii=False), encoding="utf-8")
            a.validate(work)

            too_long_ref = "2-Zettelkasten-References/REF-" + "字" * 90 + ".md"
            info["ref_path"] = too_long_ref
            (work / "meta.json").write_text(json.dumps(info, ensure_ascii=False), encoding="utf-8")
            with self.assertRaises(a.Fail) as failed:
                a.validate(work)
            self.assertEqual(failed.exception.payload["status"], "invalid_draft")
            self.assertTrue(any("240 UTF-8 bytes" in p for p in failed.exception.payload["problems"]))

    def test_truncate_utf8_edge_cases(self):
        self.assertEqual(a.truncate_utf8("你好", 0), "")
        self.assertEqual(a.truncate_utf8("你好", 2), "")
        self.assertEqual(a.truncate_utf8("你好", 3), "你")
        self.assertEqual(a.truncate_utf8("你好", 5), "你")
        self.assertEqual(a.truncate_utf8("你好", 6), "你好")
        self.assertEqual(a.truncate_utf8("a🚀b", 4), "a")
        self.assertEqual(a.truncate_utf8("a🚀b", 5), "a🚀")


if __name__ == "__main__":
    unittest.main()
