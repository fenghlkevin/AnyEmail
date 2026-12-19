import io
import unittest
from contextlib import redirect_stdout
from unittest.mock import MagicMock, patch

import watch


class StopWatcher(Exception):
    pass


class WatchTests(unittest.TestCase):
    def test_reconnect_and_deduplication(self):
        conn = MagicMock()
        conn.select.return_value = ("OK", [b"1"])
        conn.capabilities = ("IDLE",)
        conn.status.side_effect = [
            ("OK", [b"INBOX (UIDNEXT 13 UIDVALIDITY 8)"]),
            ("OK", [b"INBOX (UIDVALIDITY 8 UIDNEXT 13)"]),
            OSError("disconnected"),
            ("OK", [b"INBOX (UIDNEXT 14 UIDVALIDITY 8)"]),
            StopWatcher(),
        ]
        conn.idle.return_value.__enter__.return_value = [("EXISTS", [b"1"])]
        output = io.StringIO()
        with patch.object(watch.imaplib, "IMAP4_SSL") as factory, \
                patch.object(watch.Path, "read_text", return_value="fake"), \
                patch.object(watch.time, "sleep"), redirect_stdout(output):
            factory.return_value.__enter__.return_value = conn
            with self.assertRaises(StopWatcher):
                watch.watch({"host": "imap.example.org", "email": "test", "passwordFile": "unused"})
            self.assertEqual(factory.call_count, 2)
            conn.select.assert_called_with("INBOX", readonly=True)
            self.assertFalse(conn.fetch.called)
            self.assertEqual(output.getvalue().splitlines(), ["[8, 13]", "[8, 14]"])


if __name__ == "__main__":
    unittest.main()
