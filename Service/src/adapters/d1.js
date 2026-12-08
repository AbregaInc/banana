const clean = (params) => params.map((p) => (p === undefined ? null : typeof p === "boolean" ? Number(p) : p));

export function d1(DB) {
  const statement = (sql, params) => DB.prepare(sql).bind(...clean(params));
  return {
    async all(sql, ...params) { return (await statement(sql, params).all()).results ?? []; },
    async first(sql, ...params) { return (await statement(sql, params).first()) ?? null; },
    async run(sql, ...params) { const r = await statement(sql, params).run(); return { changes: r.meta?.changes ?? 0 }; },
    async batch(list) {
      if (!list.length) return [];
      const results = await DB.batch(list.map((s) => statement(s.sql, s.params ?? [])));
      return results.map((r) => ({ changes: r.meta?.changes ?? 0 }));
    },
  };
}
