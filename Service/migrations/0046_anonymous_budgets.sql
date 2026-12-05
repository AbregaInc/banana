-- Exact rolling-day admission. Summaries cover complete hours, and the narrow covering index
-- supplies the partial hour at the boundary. The journal never contains report text.
CREATE TABLE anonymous_receipts(kind TEXT,id TEXT,at INTEGER,bytes INTEGER,text_bytes INTEGER,PRIMARY KEY(kind,id));
CREATE INDEX anonymous_receipts_time ON anonymous_receipts(kind,at,bytes,text_bytes);
CREATE TABLE anonymous_hours(kind TEXT,h INTEGER,n INTEGER,bytes INTEGER,text_bytes INTEGER,PRIMARY KEY(kind,h));
ALTER TABLE problem_reports ADD COLUMN object_generation TEXT;
CREATE TABLE pending_reports(id TEXT PRIMARY KEY, signature TEXT NOT NULL, generation TEXT NOT NULL, at INTEGER NOT NULL,
  bytes INTEGER NOT NULL, text_bytes INTEGER NOT NULL, attachments TEXT NOT NULL);
CREATE INDEX pending_reports_age ON pending_reports(at);
CREATE TABLE report_object_trash(object_key TEXT PRIMARY KEY);
INSERT INTO anonymous_receipts SELECT 'diagnostics',id,received_at,length(CAST(payload AS BLOB)),0 FROM diagnostics;
INSERT INTO anonymous_receipts SELECT 'report',id,received_at,bytes,length(CAST(context AS BLOB))+length(CAST(numbers AS BLOB))+coalesce(length(CAST(note AS BLOB)),0) FROM problem_reports;
INSERT INTO anonymous_hours SELECT kind,at/3600000,count(*),sum(bytes),sum(text_bytes) FROM anonymous_receipts GROUP BY kind,at/3600000;
CREATE TRIGGER anonymous_count_insert AFTER INSERT ON anonymous_receipts BEGIN
  INSERT INTO anonymous_hours VALUES(NEW.kind,NEW.at/3600000,1,NEW.bytes,NEW.text_bytes)
    ON CONFLICT(kind,h) DO UPDATE SET n=n+1,bytes=bytes+excluded.bytes,text_bytes=text_bytes+excluded.text_bytes;
END;
CREATE TRIGGER anonymous_count_delete AFTER DELETE ON anonymous_receipts BEGIN
  UPDATE anonymous_hours SET n=n-1,bytes=bytes-OLD.bytes,text_bytes=text_bytes-OLD.text_bytes WHERE kind=OLD.kind AND h=OLD.at/3600000;
  DELETE FROM anonymous_hours WHERE kind=OLD.kind AND h=OLD.at/3600000 AND n=0;
END;
CREATE TRIGGER diagnostics_receipt AFTER INSERT ON diagnostics BEGIN
  INSERT INTO anonymous_receipts VALUES('diagnostics',NEW.id,NEW.received_at,length(CAST(NEW.payload AS BLOB)),0);
END;
CREATE TRIGGER diagnostics_release AFTER DELETE ON diagnostics BEGIN DELETE FROM anonymous_receipts WHERE kind='diagnostics' AND id=OLD.id; END;
CREATE TRIGGER report_reserve AFTER INSERT ON pending_reports BEGIN
  INSERT INTO anonymous_receipts VALUES('report',NEW.id,NEW.at,NEW.bytes,NEW.text_bytes);
END;
CREATE TRIGGER report_receipt AFTER INSERT ON problem_reports WHEN NOT EXISTS (SELECT 1 FROM anonymous_receipts WHERE kind='report' AND id=NEW.id) BEGIN
  INSERT INTO anonymous_receipts VALUES('report',NEW.id,NEW.received_at,NEW.bytes,length(CAST(NEW.context AS BLOB))+length(CAST(NEW.numbers AS BLOB))+coalesce(length(CAST(NEW.note AS BLOB)),0));
END;
CREATE TRIGGER report_release AFTER DELETE ON problem_reports BEGIN DELETE FROM anonymous_receipts WHERE kind='report' AND id=OLD.id; END;
CREATE TRIGGER report_abandoned AFTER DELETE ON pending_reports WHEN NOT EXISTS (SELECT 1 FROM problem_reports WHERE id=OLD.id) BEGIN
  DELETE FROM anonymous_receipts WHERE kind='report' AND id=OLD.id;
  INSERT OR IGNORE INTO report_object_trash SELECT 'reports/'||OLD.id||'/'||OLD.generation||'/'||json_extract(value,'$.name') FROM json_each(OLD.attachments);
END;

-- A guard statement at the start of a D1/SQLite batch either admits the whole batch or rolls it
-- back. No guard rows are retained. Address admission follows the same transaction.
CREATE TABLE anonymous_admission(kind TEXT,cutoff INTEGER,n INTEGER,b INTEGER,t INTEGER,max_n INTEGER,max_b INTEGER,max_t INTEGER);
CREATE TRIGGER anonymous_admit BEFORE INSERT ON anonymous_admission BEGIN
  SELECT RAISE(ABORT,'daily_quota') WHERE EXISTS (
    SELECT 1 FROM
      (SELECT coalesce(sum(n),0) n,coalesce(sum(bytes),0) b,coalesce(sum(text_bytes),0) t
       FROM anonymous_hours WHERE kind=NEW.kind AND h>NEW.cutoff/3600000) a,
      (SELECT count(*) n,coalesce(sum(bytes),0) b,coalesce(sum(text_bytes),0) t
       FROM anonymous_receipts WHERE kind=NEW.kind AND at>=NEW.cutoff AND at<(NEW.cutoff/3600000+1)*3600000) z
    WHERE a.n+z.n+NEW.n>NEW.max_n OR a.b+z.b+NEW.b>NEW.max_b OR a.t+z.t+NEW.t>NEW.max_t);
  SELECT RAISE(IGNORE);
END;

CREATE TRIGGER anonymous_address_limit BEFORE UPDATE OF n ON anonymous_shares WHEN NEW.n<0 BEGIN SELECT RAISE(ABORT,'daily_quota'); END;
