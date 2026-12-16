package store

const bananaKindWrite = `UPDATE messages SET banana_payload_kind=?1 WHERE chat_jid=?2 AND msg_id=?3
AND (?1 NOT IN ('empty','messageContextInfo') OR COALESCE(banana_payload_kind,'')='')`
