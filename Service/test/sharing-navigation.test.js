import test from 'node:test';
import assert from 'node:assert/strict';
import { canViewPage, revealCurrentPage } from '../public/app/assets/sharing-navigation.js';

test('shared feed navigation follows published feed permission and preserves content scope', () => {
  const guest = { shared: true, views: ['overview', 'nutrition'] };
  assert.equal(canViewPage(guest, 'feeds'), false);
  assert.equal(canViewPage({ ...guest, dataFeedsAllowed: true }, 'feeds'), true);
  assert.equal(canViewPage({ ...guest, preview: true, dataFeedsAllowed: true }, 'feeds'), true);
  assert.equal(canViewPage({ ...guest, dataFeedsAllowed: false }, 'feeds'), false);
  assert.equal(canViewPage(guest, 'nutrition'), true);
  assert.equal(canViewPage(guest, 'notes'), false);
  assert.equal(canViewPage(guest, 'sharing'), false);
  assert.equal(canViewPage({ shared: false, dataFeedsAllowed: true }, 'feeds'), false);
  assert.equal(canViewPage({ shared: false }, 'sharing'), true);
});

test('compact navigation reveals the active page without scrolling the document or moving focus', () => {
  let item = { left:620, right:700 };
  const nav = {
    scrollWidth:800, clientWidth:320, scrollLeft:0,
    getBoundingClientRect:() => ({left:12, right:332}),
    querySelector:selector => {
      assert.equal(selector, '[aria-current="page"]');
      return { getBoundingClientRect:() => item };
    },
  };
  revealCurrentPage(nav);
  assert.equal(nav.scrollLeft, 368);
  item = { left:120, right:190 };
  revealCurrentPage(nav);
  assert.equal(nav.scrollLeft, 368);
  item = { left:-98, right:-20 };
  revealCurrentPage(nav);
  assert.equal(nav.scrollLeft, 258);
  nav.scrollWidth = nav.clientWidth;
  revealCurrentPage(nav);
  assert.equal(nav.scrollLeft, 258);
});
