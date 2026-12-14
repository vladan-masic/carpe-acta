// Independent serial arithmetic oracle for generated SQL transition tests.
import assert from 'node:assert/strict';
export class Oracle {
  constructor(opening = 0, openingXP = 0) {
    Object.assign(this, { opening, openingXP, wallet: opening, xp: openingXP, spent: 0, order: 0 });
    this.claims = new Map(); this.days = new Map(); this.weeks = new Map();
  }
  get debt() { return [...this.claims.values()].reduce((n, c) => n + c.debt, 0); }
  grant(key, units, day, week) {
    if (this.claims.has(key)) return;
    const paid = Math.min(units, 12 - (this.days.get(day) || 0), 40 - (this.weeks.get(week) || 0));
    this.days.set(day, (this.days.get(day) || 0) + paid); this.weeks.set(week, (this.weeks.get(week) || 0) + paid);
    let repayment = Math.min(this.debt, paid); this.wallet += paid * 2 - repayment; this.xp += paid;
    for (const claim of [...this.claims.values()].filter(c => c.debt > 0).sort((a,b) => a.order - b.order)) {
      const n = Math.min(repayment, claim.debt); claim.debt -= n; claim.recovered += n; repayment -= n;
    }
    this.claims.set(key, { active: true, coins: paid * 2, xp: paid, debt: 0, recovered: 0, order: 0 });
    this.check();
  }
  toggle(key, active) {
    const c = this.claims.get(key); if (!c || c.active === active) return;
    if (!active) { const n = Math.min(this.wallet, c.coins); this.wallet -= n; this.xp -= c.xp; c.debt = c.coins - n; c.recovered = n; c.order = ++this.order; }
    else { this.wallet += c.recovered; this.xp += c.xp; c.debt = 0; c.recovered = 0; }
    c.active = active; this.check();
  }
  spend(n) { if (n <= this.wallet) { this.wallet -= n; this.spent += n; } this.check(); }
  check() {
    const cs = [...this.claims.values()];
    assert(this.wallet >= 0);
    assert.equal(this.wallet - this.debt, this.opening + cs.filter(c=>c.active).reduce((n,c)=>n+c.coins,0) - this.spent);
    assert.equal(this.xp, this.openingXP + cs.filter(c=>c.active).reduce((n,c)=>n+c.xp,0));
    assert(this.wallet + this.spent <= this.opening + cs.reduce((n,c)=>n+c.coins,0));
    for (const c of cs) assert.equal(c.debt + c.recovered, c.active ? 0 : c.coins);
  }
}
