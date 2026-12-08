package store

const bananaChatTail = "SELECT max(ts) FROM messages WHERE chat_jid=NEW.chat_jid AND deleted_for_me=0"

const bananaOrderTrigger = `CREATE TRIGGER IF NOT EXISTS banana_edit_order_v1 AFTER UPDATE OF ts, edited_ts ON messages
WHEN NEW.edited=1 AND NEW.ts>0 AND OLD.ts>0 AND NEW.deleted_at IS NULL AND
 (NEW.ts>OLD.ts OR (NEW.edited_ts>0 AND NEW.ts>NEW.edited_ts) OR NEW.ts<OLD.ts OR
  (NEW.edited_ts>NEW.ts AND NEW.edited_ts=(SELECT last_message_ts FROM chats WHERE jid=NEW.chat_jid)) OR
  (NEW.content_ts>NEW.ts AND NEW.content_ts=(SELECT last_message_ts FROM chats WHERE jid=NEW.chat_jid)))
BEGIN
 UPDATE messages SET ts=min(OLD.ts,NEW.ts,CASE WHEN NEW.edited_ts>0 THEN NEW.edited_ts ELSE NEW.ts END)
 WHERE rowid=NEW.rowid AND (NEW.ts>OLD.ts OR (NEW.edited_ts>0 AND NEW.ts>NEW.edited_ts));
 UPDATE chats SET last_message_ts=(` + bananaChatTail + `)
 WHERE jid=NEW.chat_jid AND last_message_ts IN (OLD.ts,NEW.ts,NEW.edited_ts,NEW.content_ts)
 AND last_message_ts>(` + bananaChatTail + `);
END`

func (d *DB) installBananaEditOrdering() error {
	var count int
	if err := d.sql.QueryRow("SELECT count(*) FROM sqlite_master WHERE type='trigger' AND name='banana_edit_order_v1'").Scan(&count); err != nil || count != 0 {
		return err
	}
	tx, err := d.sql.Begin()
	if err != nil {
		return err
	}
	defer tx.Rollback()
	if _, err = tx.Exec(bananaOrderTrigger); err != nil {
		return err
	}
	if _, err = tx.Exec("UPDATE messages SET ts=edited_ts WHERE edited=1 AND edited_ts>0 AND ts>edited_ts AND deleted_at IS NULL"); err != nil {
		return err
	}
	return tx.Commit()
}
