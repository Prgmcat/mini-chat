#!/usr/bin/env python3
"""为兜底索引复核构造旧库状态。

用法：
    python -I qa/scripts/fallback-db-setup.py <db-path> dup
    python -I qa/scripts/fallback-db-setup.py <db-path> clean
    python -I qa/scripts/fallback-db-setup.py <db-path> cleanup-duplicates

dup：删除唯一索引，插入 DM + 两条重复 (sender_id, client_id) + 一条 client_id=NULL。
clean：删除唯一索引，插入 DM + 一条非空 client_id + 一条 NULL。
cleanup-duplicates：删除 dup 场景中后插入的重复行，用于观察清理后索引恢复行为。
"""

import sqlite3
import sys

TS = '2026-12-10T08:00:00.000Z'


def open_db(path):
    con = sqlite3.connect(path)
    con.execute('PRAGMA wal_checkpoint(TRUNCATE)')
    return con


def ensure_conversation(con):
    # seed 已创建 users(id=1 alice, id=2 bob) 与完整 schema。
    row = con.execute("SELECT id FROM conversations WHERE dm_key='1:2'").fetchone()
    if row:
        conv_id = row[0]
    else:
        cur = con.execute(
            "INSERT INTO conversations (type, name, dm_key, created_by, created_at) VALUES ('dm', NULL, '1:2', 1, ?)",
            (TS,),
        )
        conv_id = cur.lastrowid
        for uid in (1, 2):
            con.execute(
                'INSERT INTO conversation_members (conversation_id, user_id, joined_at, last_read_message_id) VALUES (?, ?, ?, 0)',
                (conv_id, uid, TS),
            )
    return conv_id


def insert_message(con, conv_id, sender_id, content, client_id):
    con.execute(
        'INSERT INTO messages (conversation_id, sender_id, type, content, client_id, created_at) VALUES (?, ?, ?, ?, ?, ?)',
        (conv_id, sender_id, 'text', content, client_id, TS),
    )


def main():
    path, mode = sys.argv[1], sys.argv[2]
    con = open_db(path)
    con.execute('DROP INDEX IF EXISTS idx_messages_sender_client')
    con.execute('DROP INDEX IF EXISTS idx_messages_sender_client_lookup')
    conv_id = ensure_conversation(con)

    if mode == 'dup':
        insert_message(con, conv_id, 1, 'first duplicate-key message', 'dup-key')
        insert_message(con, conv_id, 1, 'second duplicate-key message', 'dup-key')
        insert_message(con, conv_id, 1, 'legacy null client_id', None)
    elif mode == 'clean':
        insert_message(con, conv_id, 1, 'clean key message', 'clean-key')
        insert_message(con, conv_id, 1, 'legacy null client_id', None)
    elif mode == 'cleanup-duplicates':
        con.execute("DELETE FROM messages WHERE client_id='dup-key' AND content='second duplicate-key message'")
    else:
        raise SystemExit(f'unknown mode {mode}')

    con.commit()
    rows = con.execute('SELECT COUNT(*) FROM messages').fetchone()[0]
    dup_pairs = con.execute(
        'SELECT sender_id, client_id, COUNT(*) FROM messages WHERE client_id IS NOT NULL GROUP BY sender_id, client_id HAVING COUNT(*) > 1'
    ).fetchall()
    indexes = con.execute('SELECT name FROM pragma_index_list("messages")').fetchall()
    print(f'{mode}: rows={rows} duplicate_pairs={dup_pairs} indexes={indexes}')
    con.close()


if __name__ == '__main__':
    main()
