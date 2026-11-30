import type { SqliteDatabase, SqliteExecutor, SqliteValue } from '@earendil-works/chord/sqlite';

type EncodedValue =
  | { type: 'null' }
  | { type: 'text'; value: string }
  | { type: 'integer'; value: string }
  | { type: 'blob'; value: number[] }
  | { type: 'real'; value: number };

type NativeResult<T> = { ok: true; value: T } | { ok: false; error: { message: string; code?: string | number } };

function unwrap<T>(raw: string): T {
  const result = JSON.parse(raw) as NativeResult<T>;
  if (!result.ok) {
    const error = new Error(result.error.message) as Error & { code?: string | number };
    error.code = result.error.code;
    throw error;
  }
  return result.value;
}

function encode(value: SqliteValue): EncodedValue {
  if (value === null) return { type: 'null' };
  if (typeof value === 'string') return { type: 'text', value };
  if (typeof value === 'bigint') return { type: 'integer', value: String(value) };
  if (value instanceof Uint8Array) return { type: 'blob', value: Array.from(value) };
  if (typeof value === 'number' && Number.isFinite(value)) {
    if (Number.isInteger(value) && !Number.isSafeInteger(value)) throw new RangeError('Unsafe SQLite integer');
    return Number.isInteger(value) ? { type: 'integer', value: String(value) } : { type: 'real', value };
  }
  throw new TypeError('Unsupported SQLite parameter');
}

function decode(value: EncodedValue): SqliteValue {
  if (value.type === 'null') return null;
  if (value.type === 'blob') return Uint8Array.from(value.value);
  if (value.type === 'integer') {
    const number = Number(value.value);
    if (!Number.isSafeInteger(number)) throw new RangeError('SQLite integer exceeds JavaScript safe range');
    return number;
  }
  return value.value;
}

/** Pi's existing SqliteStorage sits above this platform facade. No Pi storage or task semantics live here. */
export class NativeDatabase implements SqliteDatabase {
  id: number;
  tail: Promise<unknown> = Promise.resolve();
  closing = false;
  closed = false;

  constructor(path: string = nativeDatabasePath) {
    this.id = unwrap<number>(nativeDatabaseOpen(path));
  }

  enqueue<T>(job: () => Promise<T>): Promise<T> {
    if (this.closing) return Promise.reject(new Error('SQLite database is closed'));
    const result = this.tail.then(job);
    this.tail = result.catch(() => {});
    return result;
  }

  executor(scope?: { active: boolean }): SqliteExecutor {
    const query = async (sql: string, params: SqliteValue[], mode: 'exec' | 'run' | 'rows'): Promise<Record<string, SqliteValue>[]> => {
      if (this.closed || (scope && !scope.active)) throw new Error('SQLite transaction handle is no longer active');
      const rows = unwrap<Record<string, EncodedValue>[]>(
        nativeDatabaseQuery(this.id, sql, JSON.stringify(params.map(encode)), mode),
      );
      return rows.map((row) => Object.fromEntries(Object.entries(row).map(([key, value]) => [key, decode(value)])));
    };
    return {
      exec: async (sql: string) => { await query(sql, [], 'exec'); },
      run: async (sql: string, ...params: SqliteValue[]) => { await query(sql, params, 'run'); },
      runCounted: async (sql: string, ...params: SqliteValue[]) => {
        await query(sql, params, 'run');
        const rows = await query('SELECT changes() AS count', [], 'rows');
        return Number(rows[0]?.count ?? 0);
      },
      get: async <T extends object>(sql: string, ...params: SqliteValue[]) => (await query(sql, params, 'rows'))[0] as T | undefined,
      all: async <T extends object>(sql: string, ...params: SqliteValue[]) => (await query(sql, params, 'rows')) as T[],
    };
  }

  exec(sql: string): Promise<void> { return this.enqueue(() => this.executor().exec(sql)); }
  run(sql: string, ...params: SqliteValue[]): Promise<void> { return this.enqueue(() => this.executor().run(sql, ...params)); }
  runCounted(sql: string, ...params: SqliteValue[]): Promise<number> {
    return this.enqueue(() => this.executor().runCounted(sql, ...params));
  }
  get<T extends object>(sql: string, ...params: SqliteValue[]): Promise<T | undefined> {
    return this.enqueue(() => this.executor().get<T>(sql, ...params));
  }
  all<T extends object>(sql: string, ...params: SqliteValue[]): Promise<T[]> {
    return this.enqueue(() => this.executor().all<T>(sql, ...params));
  }

  transaction<T>(callback: (tx: SqliteExecutor) => Promise<T>): Promise<T> {
    return this.enqueue(async () => {
      const scope = { active: true };
      const tx = this.executor(scope);
      await tx.exec('BEGIN IMMEDIATE');
      try {
        const result = await callback(tx);
        scope.active = false;
        await this.executor().exec('COMMIT');
        return result;
      } catch (error) {
        scope.active = false;
        try { await this.executor().exec('ROLLBACK'); }
        catch (rollback) { throw new AggregateError([error, rollback], 'SQLite transaction failed and rollback failed'); }
        throw error;
      }
    });
  }

  close(): Promise<void> {
    if (this.closing) return this.tail.then(() => undefined);
    this.closing = true;
    const result = this.tail.then(() => {
      unwrap<unknown>(nativeDatabaseClose(this.id));
      this.closed = true;
    });
    this.tail = result;
    return result;
  }
}
