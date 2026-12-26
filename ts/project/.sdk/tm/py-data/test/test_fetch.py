# ProjectName Data — paging drain tests.
#
# Driven with a fake client rather than the SDK: the drain loop's contract is
# with the paging state the SDK's paging feature publishes on the client
# (`client._paging["last"]`), so a fake that publishes the same shape tests
# the real contract without a network or a generated SDK in the loop.

from __future__ import annotations

import warnings
import weakref

import pytest

from projectname_data.fetch import drain, _next_ctrl, _last_paging, MAX_PAGES_DEFAULT


class FakeClient:
    """Publishes paging state exactly as the SDK's paging feature does."""

    def __init__(self, pages):
        self.pages = pages
        self.calls = []
        self._paging = None

    def call(self, ctrl):
        self.calls.append(ctrl)
        idx = len(self.calls) - 1
        if idx >= len(self.pages):
            return []
        rows, paging = self.pages[idx]
        self._paging = {"last": paging}
        return rows


def paging(has_more=False, cursor=None, next_page=None, next_link=None, **more):
    return {
        "page": None, "totalCount": None, "nextPage": next_page,
        "next": next_link, "cursor": cursor, "hasMore": has_more, **more,
    }


class TestDrain:

    def test_single_page_makes_one_call(self):
        c = FakeClient([([{"a": 1}], paging(has_more=False))])
        rows = drain(c.call, c, quiet=True)
        assert rows == [{"a": 1}]
        assert len(c.calls) == 1

    def test_cursor_paging_drains_every_page(self):
        c = FakeClient([
            ([{"a": 1}], paging(has_more=True, cursor="c1")),
            ([{"a": 2}], paging(has_more=True, cursor="c2")),
            ([{"a": 3}], paging(has_more=False)),
        ])
        rows = drain(c.call, c, quiet=True)
        assert [r["a"] for r in rows] == [1, 2, 3]
        assert c.calls[1] == {"paging": {"cursor": "c1"}}
        assert c.calls[2] == {"paging": {"cursor": "c2"}}

    def test_page_number_paging(self):
        c = FakeClient([
            ([{"a": 1}], paging(has_more=True, next_page=2)),
            ([{"a": 2}], paging(has_more=False)),
        ])
        rows = drain(c.call, c, quiet=True)
        assert len(rows) == 2
        assert c.calls[1] == {"paging": {"nextPage": 2}}

    def test_every_part_goes_back(self):
        # Which one to ask with is the paging feature's to say.
        nxt = _next_ctrl(paging(has_more=True, cursor="c1", next_page=5))
        assert nxt == {"paging": {"cursor": "c1", "nextPage": 5}}

    def test_limit_truncates_and_stops_early(self):
        c = FakeClient([
            ([{"a": 1}, {"a": 2}], paging(has_more=True, cursor="c1")),
            ([{"a": 3}], paging(has_more=False)),
        ])
        rows = drain(c.call, c, limit=2, quiet=True)
        assert len(rows) == 2
        assert len(c.calls) == 1

    def test_no_paging_state_degrades_to_one_call(self):
        # An SDK with the paging feature inactive genuinely has one page.
        # That is correct degradation, not an error.
        class NoPaging:
            def __init__(self):
                self.n = 0

            def call(self, ctrl):
                self.n += 1
                return [{"a": 1}]

        c = NoPaging()
        rows = drain(c.call, c, quiet=True)
        assert len(rows) == 1
        assert c.n == 1

    def test_empty_page_claiming_more_stops(self):
        c = FakeClient([
            ([], paging(has_more=True, next_page=2)),
            ([{"a": 1}], paging(has_more=False)),
        ])
        rows = drain(c.call, c, quiet=True)
        assert rows == []
        assert len(c.calls) == 1

    def test_an_empty_page_with_a_new_cursor_goes_on(self):
        c = FakeClient([
            ([], paging(has_more=True, cursor="c1")),
            ([{"a": 1}], paging(has_more=True, cursor="c2")),
            ([], paging(has_more=True, cursor="c2", next_page=4)),
            ([{"a": 2}], paging(has_more=False)),
        ])
        rows = drain(c.call, c, quiet=True)
        assert rows == [{"a": 1}]
        assert len(c.calls) == 3

    def test_a_cursor_that_comes_back_goes_on(self):
        # A scroll is asked for with one id until it has no more rows.
        c = FakeClient([
            ([{"a": 1}], paging(has_more=True, cursor="same")),
            ([{"a": 2}], paging(has_more=True, cursor="same")),
            ([{"a": 3}], paging(has_more=True, cursor="same")),
            ([], paging(has_more=False)),
        ])
        with warnings.catch_warnings():
            warnings.simplefilter("error")
            rows = drain(c.call, c, quiet=True)
        assert rows == [{"a": 1}, {"a": 2}, {"a": 3}]

    def test_rows_that_nothing_can_ask_for_warn(self):
        c = FakeClient([
            ([{"a": 1}], paging(has_more=True, next_page=2)),
            ([{"a": 2}], paging(next_page=2, unreachable=True)),
        ])
        with pytest.warns(UserWarning, match="more rows than the 2 fetched"):
            rows = drain(c.call, c, quiet=True)
        assert len(rows) == 2

    def test_max_pages_backstop_warns(self):
        pages = [([{"a": i}], paging(has_more=True, cursor=f"c{i}"))
                 for i in range(10)]
        c = FakeClient(pages)
        with pytest.warns(UserWarning, match="max_pages"):
            rows = drain(c.call, c, max_pages=3, quiet=True)
        assert len(rows) == 3

    def test_a_next_link_is_passed_on(self):
        # The paging feature builds the next request from the link.
        nxt = _next_ctrl(paging(has_more=True, next_link="/w?after=b3", next_page=5))
        assert nxt == {"paging": {"next": "/w?after=b3", "nextPage": 5}}

    def test_has_more_without_a_usable_token_stops(self):
        c = FakeClient([([{"a": 1}], paging(has_more=True))])
        rows = drain(c.call, c, quiet=True)
        assert len(rows) == 1
        assert len(c.calls) == 1


class Listed:
    """An SDK list item: its record is read through data_get()."""

    def __init__(self, rec, reads):
        self._data = rec
        self._reads = reads

    def data_get(self):
        self._reads.append(self._data["a"])
        return dict(self._data)


class TestDrainHoldsRecords:

    def test_each_page_is_read_into_plain_records_before_the_next_is_fetched(self):
        reads = []
        alive = []
        script = [
            [{"a": 1}, {"a": 2}], paging(has_more=True, cursor="c1"),
            [{"a": 3}], paging(has_more=True, cursor="c2"),
            [{"a": 4}], paging(has_more=False),
        ]

        class Client:
            _paging = None

        c = Client()

        def call(ctrl):
            # Every item a page before this one handed out has been let go.
            assert [ref() for ref in alive if ref() is not None] == []
            recs, c._paging = script.pop(0), {"last": script.pop(0)}
            page = [Listed(rec, reads) for rec in recs]
            alive.extend(weakref.ref(item) for item in page)
            return page

        rows = drain(call, c, quiet=True)
        assert rows == [{"a": 1}, {"a": 2}, {"a": 3}, {"a": 4}]
        assert reads == [1, 2, 3, 4]

    def test_a_limit_reads_only_the_rows_it_keeps(self):
        reads = []
        c = FakeClient([
            ([Listed({"a": 1}, reads), Listed({"a": 2}, reads)], paging(has_more=True, cursor="c1")),
            ([Listed({"a": 3}, reads), Listed({"a": 4}, reads)], paging(has_more=False)),
        ])
        rows = drain(c.call, c, limit=3, quiet=True)
        assert rows == [{"a": 1}, {"a": 2}, {"a": 3}]
        assert reads == [1, 2, 3]


class TestPagingHelpers:

    def test_last_paging_absent(self):
        class Bare:
            pass

        assert _last_paging(Bare()) is None

    def test_last_paging_present(self):
        class C:
            _paging = {"last": {"hasMore": True}}

        assert _last_paging(C()) == {"hasMore": True}

    def test_max_pages_default_is_a_backstop_not_a_limit(self):
        assert MAX_PAGES_DEFAULT >= 1000
