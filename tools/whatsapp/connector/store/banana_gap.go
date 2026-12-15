package store

const bananaGapSQL = `SELECT ts, rowid, msg_id FROM messages
WHERE chat_jid=? AND (ts,rowid)>(?,?) AND deleted_for_me=0 AND revoked=0 AND payload_purged_at IS NULL
AND banana_payload_kind IN ('desktopUnavailable','desktopPoll','desktopAlbum')
ORDER BY ts,rowid LIMIT 1`

func (d *DB) BananaGapAfter(chat string, stamp, row int64) (int64, int64, string, error) {
	var ts, id int64
	var message string
	err := d.sql.QueryRowContext(storeCtx(), bananaGapSQL, chat, stamp, row).Scan(&ts, &id, &message)
	return ts, id, message, err
}
