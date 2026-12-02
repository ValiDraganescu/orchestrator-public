// Which input gets the username when the vault fills a password.
"use strict";

const { test } = require("node:test");
const assert = require("node:assert/strict");
const { JSDOM } = require("jsdom");
const { findUsernameField } = require("../src/content/username-field.js");

function dom(body) {
  return new JSDOM(`<!doctype html><html><body>${body}</body></html>`).window.document;
}
// jsdom has no layout: elements marked data-hidden stand in for display:none.
const isVisible = (el) => !el.closest("[data-hidden]");

// namecheap.com/myaccount/login (2026-11): ASP.NET puts the whole page in
// one <form>; a hidden header dropdown repeats the login; the footer has a
// newsletter type=email box after the login.
const NAMECHEAP = `
<form id="aspnetForm">
  <input type="hidden" name="__VIEWSTATE">
  <div class="gb-dropdown__holder" data-hidden>
    <fieldset>
      <input type="text" name="LoginUserName" placeholder="Username">
      <input type="password" name="LoginPassword" id="gb-signin-password-input">
    </fieldset>
  </div>
  <input type="search" name="siteSearchQuery" placeholder="Search Namecheap">
  <div class="login">
    <h2>Log in to your account</h2>
    <fieldset>
      <div><label>Username</label><input type="text" name="LoginUserName" autocomplete="on"></div>
      <div><label>Password</label><input type="password" id="main-pw" name="LoginPassword" autocomplete="on"></div>
    </fieldset>
    <input type="submit" value="Sign in">
  </div>
  <footer><input type="email" name="email" placeholder="you@yours.com"></footer>
</form>`;

test("namecheap: the login's username box, not the footer newsletter email", () => {
  const doc = dom(NAMECHEAP);
  const field = findUsernameField(doc.getElementById("main-pw"), { isVisible });
  assert.ok(field);
  assert.equal(field.name, "LoginUserName");
  assert.equal(field.closest("[data-hidden]"), null);
});

test("prefers a username-named input over a nearer unrelated text input", () => {
  const doc = dom(`<form>
    <input type="email" id="email" name="email">
    <input type="text" id="coupon" name="promo">
    <input type="password" id="pw">
  </form>`);
  assert.equal(findUsernameField(doc.getElementById("pw"), { isVisible }).id, "email");
});

test("a confirm-password field finds the username, not the first password", () => {
  const doc = dom(`<form>
    <input type="text" id="u" name="username">
    <input type="password" id="p1"><input type="password" id="p2">
  </form>`);
  assert.equal(findUsernameField(doc.getElementById("p2"), { isVisible }).id, "u");
});

test("falls back to an input after the password when none precedes it", () => {
  const doc = dom(`<div><input type="password" id="pw"><input type="text" id="after" name="login"></div>`);
  assert.equal(findUsernameField(doc.getElementById("pw"), { isVisible }).id, "after");
});

test("nothing text-like on the page: null", () => {
  const doc = dom(`<input type="password" id="pw"><input type="search">`);
  assert.equal(findUsernameField(doc.getElementById("pw"), { isVisible }), null);
});
