#!/usr/bin/env python3
"""Generate synthetic databases. Never reads Apple application data."""
import gzip
import json
import sqlite3
from pathlib import Path

root = Path(__file__).parent

def varint(number):
    result = bytearray()
    while number > 127:
        result.append((number & 127) | 128)
        number >>= 7
    return bytes(result + bytes([number]))

def field(number, value):
    return varint(number * 8 + 2) + varint(len(value)) + value

def body(text):
    return gzip.compress(field(2, b'\x10\x00' + field(3, field(2, text.encode()))), mtime=0)

# NSArchiver's synthetic NSAttributedString("Hello 😀\\nWorld"), not a user message.
attributed = bytes.fromhex(
    '040b73747265616d747970656481e803840140848484124e5341747472696275746564537472696e6700'
    '8484084e534f626a656374008592848484084e53537472696e67019484012b1048656c6c6f20f09f9880'
    '0a576f726c648684026949010e928484840c4e5344696374696f6e6172790094840169008686')
(root / 'attributedBody.bin').write_bytes(attributed)
# Two people share one number to exercise ambiguous matches.
contacts = [
    {'id': 'contact-1', 'name': 'Fixture Person', 'phones': ['777 000 111'], 'emails': ['Fixture@Example.invalid']},
    {'id': 'contact-2', 'name': 'Shared Phone A', 'phones': ['+1 (555) 010-0999'], 'emails': []},
    {'id': 'contact-3', 'name': 'Shared Phone B', 'phones': ['5550100999'], 'emails': []},
]
(root / 'contacts.json').write_text(json.dumps(contacts, indent=2) + '\n')
(root / 'note.gz').write_bytes(body('Shopping\nMilk\n😀\n\ufffc'))
for name in ['chat.db', 'NoteStore.sqlite', 'unknown.sqlite']:
    (root / name).unlink(missing_ok=True)
    database = sqlite3.connect(root / name)
    if name == 'chat.db':
        database.executescript('''
            CREATE TABLE chat (guid TEXT, display_name TEXT, chat_identifier TEXT);
            CREATE TABLE handle (id TEXT);
            CREATE TABLE message (guid TEXT, text TEXT, attributedBody BLOB, date INTEGER, is_from_me INTEGER, is_read INTEGER, handle_id INTEGER);
            CREATE TABLE chat_message_join (chat_id INTEGER, message_id INTEGER);
            CREATE TABLE chat_handle_join (chat_id INTEGER, handle_id INTEGER);
            INSERT INTO chat VALUES ('chat-1', 'Synthetic chat', 'fixture@example.invalid');
            INSERT INTO handle VALUES ('fixture@example.invalid');
            INSERT INTO chat_handle_join VALUES (1, 1);
            INSERT INTO message VALUES ('m1', 'Plain fixture', NULL, 700000000000000000, 0, 0, 1);
            INSERT INTO chat_message_join VALUES (1, 1);
            INSERT INTO chat_message_join VALUES (1, 2);
            INSERT INTO chat_message_join VALUES (1, 3);
        ''')
        database.execute('INSERT INTO message VALUES (?, NULL, ?, ?, 1, 0, 1)', ('m2', attributed, 700000001000000000))
        database.execute('INSERT INTO message VALUES (?, NULL, ?, ?, 1, 1, 1)', ('m3', b'unknown', 700000002000000000))
    elif name == 'NoteStore.sqlite':
        database.executescript('''
            CREATE TABLE ZICCLOUDSYNCINGOBJECT (Z_PK INTEGER PRIMARY KEY, ZTITLE1 TEXT, ZTITLE2 TEXT, ZFOLDER INTEGER, ZISPASSWORDPROTECTED INTEGER, ZMARKEDFORDELETION INTEGER);
            CREATE TABLE ZICNOTEDATA (ZNOTE INTEGER, ZDATA BLOB);
            INSERT INTO ZICCLOUDSYNCINGOBJECT VALUES (1, NULL, 'Fixture folder', NULL, 0, 0);
            INSERT INTO ZICCLOUDSYNCINGOBJECT VALUES (2, 'Shopping', NULL, 1, 0, 0);
            INSERT INTO ZICCLOUDSYNCINGOBJECT VALUES (3, 'Locked', NULL, 1, 1, 0);
            INSERT INTO ZICCLOUDSYNCINGOBJECT VALUES (4, 'Deleted', NULL, 1, 0, 1);
        ''')
        database.execute('INSERT INTO ZICNOTEDATA VALUES (2, ?)', (body('Shopping\nMilk\n😀\n\ufffc'),))
        database.execute('INSERT INTO ZICNOTEDATA VALUES (3, ?)', (body('Do not expose locked text'),))
    else:
        database.execute('CREATE TABLE unknown (value TEXT)')
    database.commit()
    database.close()
