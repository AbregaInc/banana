export function canViewPage(account, id) {
  if (id === 'feeds') return Boolean(account?.shared && account.dataFeedsAllowed);
  return !account?.shared || account.views.includes(id);
}

export function revealCurrentPage(nav) {
  if (nav.scrollWidth <= nav.clientWidth) return;
  const selected = nav.querySelector('[aria-current="page"]');
  if (!selected) return;
  const bounds = nav.getBoundingClientRect(), item = selected.getBoundingClientRect();
  if (item.left < bounds.left) nav.scrollLeft += Math.floor(item.left - bounds.left);
  else if (item.right > bounds.right) nav.scrollLeft += Math.ceil(item.right - bounds.right);
}
