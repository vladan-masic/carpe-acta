import { useEffect, useRef, useState, type ReactNode } from 'react';
import { AppToolbar } from '../components/AppToolbar';
import { AppFooter } from '../components/AppFooter';
import { LanguageSelector } from '../components/LanguageSelector';
import { getInitialLocale } from '../i18n/locales';
import { messages } from '../i18n/messages';
import botanical from '../assets/illustrations/botanical-details.webp';
import { hallUnlock, buildReason, construct, cost, expeditionCost, expeditionReward, explore, exploreReason, hero, initialRealm, MAX_LEVEL, resources, reward, buySupply, supplyAmount, supplyReason, materialBuildings, type Building, type Route, type Stock, type Material, type Realm } from './model';
import { realmCopy, type RealmCopy } from './copy';
import { RewardSimulator } from './RewardSimulator';
import { VillageScene } from './VillageScene';
import { ExplorationArtwork } from './ExplorationArtwork';
import { BuildingArtwork } from './artwork';
import { BuildingActivities } from './BuildingActivities';
import { expansionCopy } from './expansionCopy';
import { contracts, destinations, researchCatalog, tradeRate } from './catalog';
import './realm.css';
import { useRealmStore } from './useRealmStore';
import { useAuth } from '../hooks/useAuth';
import { AuthPanel } from '../components/AuthPanel';
import { authMessages } from '../i18n/auth';
import { useAccountRealmStore } from './useAccountRealmStore';
import { AccountSaveStatus } from './AccountSaveStatus';
import { accountCopy } from './accountCopy';
import { SaveStatus } from './SaveStatus';
import { persistenceCopy } from './persistenceCopy';

import { HeroPortrait, ResourceIcon } from './ResourceArtwork';
const materials: Material[] = ['wood', 'stone', 'food', 'iron'];
function ResourceLine({ stock, copy }: { stock: Stock; copy: RealmCopy }) {
  return <ul className="realm-resource-line">{resources.filter(key => stock[key] > 0).map(key => <li key={key}><ResourceIcon resource={key}/> {stock[key]} {copy.resources[key]}</li>)}</ul>;
}
type Auth = ReturnType<typeof useAuth>;
export function RealmPage() {
  const auth = useAuth();
  const [locale, setLocale] = useState(getInitialLocale);
  const [theme, setTheme] = useState(() => window.matchMedia?.('(prefers-color-scheme: dark)').matches ? 'dark' : 'light');
  if (auth.loading) return <div className="realm-preview"><p role="status">{authMessages[locale].loading}</p></div>;
  const props = { auth, locale, setLocale, theme, setTheme };
  return auth.session && auth.client
    ? <AccountRealm key={auth.session.user.id} {...props}/>
    : <GuestRealm key="guest" {...props}/>;
}
type ScreenProps = { theme: string; setTheme: (theme: string) => void; auth: Auth; locale: ReturnType<typeof getInitialLocale>; setLocale: (locale: ReturnType<typeof getInitialLocale>) => void };
function GuestRealm(props: ScreenProps) {
  const persistence = useRealmStore();
  return <RealmScreen {...props} state={persistence.state} store={persistence.store} paused={persistence.status !== 'saved'}
    saveStatus={<SaveStatus store={persistence.store} view={persistence} locale={props.locale}/>}/>;
}
function AccountRealm(props: ScreenProps) {
  const persistence = useAccountRealmStore(props.auth.client!, props.auth.session!.user.id);
  return <RealmScreen {...props} state={persistence.state} store={persistence.store} paused={persistence.status !== 'cloud'}
    saveStatus={<AccountSaveStatus store={persistence.store} view={persistence} locale={props.locale}/>}/>;
}
function RealmScreen({ auth, locale, setLocale, theme, setTheme, state, store, paused, saveStatus }: ScreenProps & {
  state: Realm; store: { change: (action: (state: Realm) => Realm, reset?: boolean) => Promise<Realm | null> }; paused: boolean; saveStatus: ReactNode;
}) {
  const [selected, setSelected] = useState<Building | null>('hall');
  const [route, setRoute] = useState<Route>('gather');
  const [feedback, setFeedback] = useState('');
  const resetDialog = useRef<HTMLDialogElement>(null);
  const detailHeading = useRef<HTMLHeadingElement>(null);
  const c = auth.session ? { ...realmCopy[locale], prototype: accountCopy[locale].prototype } : realmCopy[locale];
  const e = expansionCopy[locale], profile = hero(state.xp), village = state.village;
  const target = selected ? village.levels[selected] + 1 : 0;
  const reason = selected ? buildReason(state, selected) : 'ready';
  const expeditionReason = exploreReason(state);
  const selectedMaterial = materials.find(material => materialBuildings[material] === selected);
  useEffect(() => { document.documentElement.dataset.theme = theme; }, [theme]);
  useEffect(() => { document.documentElement.lang = locale; document.title = `${c.realm} · Carpe Acta`; setFeedback(''); }, [locale, c.realm]);
  function selectBuilding(building: Building) {
    setSelected(building);
    requestAnimationFrame(() => {
      detailHeading.current?.focus({ preventScroll: true });
      detailHeading.current?.scrollIntoView({ block: window.matchMedia('(max-width: 900px)').matches ? 'start' : 'nearest' });
    });
  }
  async function change(action: (current: Realm) => Realm, message: string | ((next: Realm) => string), reset = false) {
    setFeedback('');
    const next = await store.change(action, reset);
    if (next) setFeedback(typeof message === 'string' ? message : message(next));
    return next;
  }
  return <div className="realm-preview" id="page-top" tabIndex={-1}>
    <div className="realm-shell">
      <AppToolbar label={c.menu} navigation={<nav className="section-navigation" aria-label={c.menu}>
        <a href="/">{c.home}</a><a href="/tasks">{c.tasks}</a><a href="/realm" aria-current="page">{c.realm}</a>
      </nav>}>
        <label className="realm-theme">{c.theme}<select value={theme} onChange={e => setTheme(e.target.value)}><option value="light">{c.light}</option><option value="dark">{c.dark}</option></select></label>
        <AuthPanel locale={locale} auth={auth}/>
        <LanguageSelector ariaLabel={c.language} locale={locale} onSelectLocale={setLocale}/>
      </AppToolbar>
      <main>
        <header className="realm-intro"><div><p className="realm-eyebrow">{c.realm}</p><h1>{c.lead}<br/><em>{c.accent}</em></h1><p>{c.intro}</p></div>
          <section className="realm-balances" aria-label={c.village}>{resources.map(key => <div className={`realm-balance realm-${key}`} key={key}>
            <ResourceIcon resource={key}/><div><span>{c.resources[key]}</span><strong>{village.stock[key]}</strong></div>
          </div>)}</section>
          <p className="realm-note">{c.note}<span aria-hidden="true"> ♥</span><img src={botanical} alt=""/></p>
        </header>
        {saveStatus}
        <fieldset className="realm-game-controls" disabled={paused} aria-label={c.realm}>
        <RewardSimulator state={state} copy={c} onEvent={event => {
          void change(current => reward(current, event), next => c.outcomes[state.rewards.history.some(row => row.id === event.id) ? 'duplicate' : next.rewards.history[0].outcome]);
        }}/>
        <p className="realm-feedback" role="status" aria-label={c.simulator}>{feedback}</p>
        <div className="realm-workspace" data-selected={Boolean(selected)}>
          <VillageScene village={village} selected={selected} onSelect={selectBuilding} copy={c} expansion={e}/>
          {selected && <aside className="realm-detail realm-paper" aria-labelledby="realm-detail-heading">
            <div className="realm-detail-header">{village.levels[selected] > 0 && <div className="realm-detail-art"><BuildingArtwork building={selected} level={village.levels[selected]}/></div>}<div><p className="realm-eyebrow">{c.overview}</p>
              <h2 id="realm-detail-heading" ref={detailHeading} tabIndex={-1}>{c.buildings[selected]}</h2><p>{village.levels[selected] ? `${c.level} ${village.levels[selected]} / ${MAX_LEVEL}` : c.plot}</p></div>
              <button className="realm-close" aria-label={c.close} onClick={() => { const previous = selected; setSelected(null); requestAnimationFrame(() => document.getElementById(`plot-${previous}`)?.focus()); }}>×</button></div>
            <p>{c.functions[selected]}</p>
            {target <= MAX_LEVEL && <>
              <h3>{c.benefits}</h3><div className="realm-benefit">
                {selected === 'hall' ? <><strong>{c.hallBenefit}: {Math.min(MAX_LEVEL, village.levels.hall + 1)} → {Math.min(MAX_LEVEL, target + 1)}</strong><p>{c.hallSupply}: +{village.levels.hall - 1} → +{target - 1}</p><p>{c.hallUnlock}</p></> :
                  selected === 'workshop' ? <><strong>{c.workshopBenefit}: +{village.levels.workshop * 2} → +{target * 2}</strong><p>{c.workshopUnlock}: {Math.min(MAX_LEVEL, target + 2)}</p></> :
                  selectedMaterial ? <strong>{c.bundleBenefit}: {selected === 'mine' && village.levels.mine === 0 ? '—' : supplyAmount(village, selectedMaterial)} → {supplyAmount({ ...village, levels: { ...village.levels, [selected]: target } }, selectedMaterial)}</strong> : <p>{c.level} {target}: {selected === 'academy' ? e.researchNames[researchCatalog[target - 1].id] : selected === 'guild' ? e.destinations[destinations[target - 1].id] : selected === 'tavern' ? e.travelers[contracts[target - 1].id] : `${tradeRate(target).pay} → ${tradeRate(target).receive} · ${e.marketHelp}`}</p>}
              </div>
              <p>{e.requires}: {c.buildings.hall} {Math.max(hallUnlock[selected], selected === 'hall' ? village.levels.hall : target - 1)}{target >= 3 && selected !== 'workshop' ? ` · ${c.buildings.workshop} ${target - 2}` : ''}</p>
              <h3>{c.requirements} <span>· {c.level} {target}</span></h3>
              <ul className="realm-cost">{resources.filter(key => cost(selected, target, village)[key] > 0).map(key => <li key={key}><span><ResourceIcon resource={key}/> {c.resources[key]}</span><strong>{cost(selected, target, village)[key]}</strong><small data-enough={village.stock[key] >= cost(selected, target, village)[key]}>{village.stock[key]} / {cost(selected, target, village)[key]} {village.stock[key] >= cost(selected, target, village)[key] ? '✓' : '−'}</small></li>)}</ul>
            </>}
            {reason !== 'maximum' && <p className="realm-duration">{c.instant}</p>}
            <button className={`realm-build ${reason === 'maximum' ? 'realm-fully-upgraded' : 'realm-primary'}`} disabled={reason !== 'ready'} aria-describedby="realm-build-reason" onClick={() => { void change(current => construct(current, selected), c.built); requestAnimationFrame(() => detailHeading.current?.focus({ preventScroll: true })); }}>{reason === 'maximum' ? `${c.fullyUpgraded} — ${c.level} ${MAX_LEVEL}` : village.levels[selected] ? `${c.upgrade} ${target}` : c.construct}</button>
            <p id="realm-build-reason" className="realm-hint">{c.reasons[reason]}</p>

          </aside>}
        </div>
        {selected && ['marketplace', 'academy', 'guild', 'tavern'].includes(selected) && <div className="realm-activities-panel realm-paper"><BuildingActivities building={selected} state={state} copy={c} expansion={e} onAction={action => { void change(action, e.changed); }}/></div>}
        <details className="realm-artwork-note"><summary>{c.artwork}</summary><p>{c.artworkHelp}</p></details>
        <section className="realm-supplies realm-paper" aria-labelledby="realm-supply-heading">
          <h2 id="realm-supply-heading">{c.supplies}</h2><p>{c.suppliesHelp}</p>
          <div className="realm-supply-grid">{materials.map(material => <div key={material}>
            <strong><ResourceIcon resource={material}/> {c.resources[material]}</strong><p>+{supplyAmount(village, material)} <ResourceIcon resource="coins"/> {c.forCoins}</p>
            <button aria-describedby={`supply-${material}`} disabled={supplyReason(state, material) !== 'ready'} onClick={() => { void change(current => buySupply(current, material), c.bought); }}>{c.buyResource[material]}</button>
            <small id={`supply-${material}`}>{c.reasons[supplyReason(state, material)]}</small>
          </div>)}</div>
        </section>
        <div className="realm-summary">
          <section className="realm-paper"><h2>{c.hero}</h2><div className="realm-hero-profile"><HeroPortrait/><div><strong>{c.heroName}</strong><p>{c.level} {profile.level} · {profile.progress} / {profile.next} {c.xp}</p></div></div>
            <progress aria-label={c.xp} value={profile.progress} max={profile.next}/><p>{c.scouting}: {Math.min(3, profile.level - 1)} / 3 {c.stages}</p><p>{c.heroHelp}</p></section>
          <section className="realm-paper"><h2>{c.goals}</h2><ul className="realm-goals">{[[c.goalHall, village.levels.hall >= 2], [c.goalMine, village.levels.mine >= 1], [c.goalForest, village.explored === 3]].map(([label, complete]) => <li key={String(label)}><span role="img" aria-label={complete ? c.complete : c.pending}>{complete ? '✓' : '○'}</span>{label}</li>)}</ul></section>
          <section className="realm-paper"><h2>{c.events}</h2>{state.journal.length ? <ol className="realm-journal">{state.journal.map(event => <li key={event.id}>{event.kind === 'built' ? `${c.eventBuilt}: ${c.buildings[event.building!]}` : `${c.returned}: ${event.stage}`}</li>)}</ol> : <p>{c.emptyJournal}</p>}</section>
        </div>
        <section className="realm-exploration realm-paper" aria-labelledby="realm-explore"><div><p className="realm-eyebrow">{c.region} · {c.stage} {Math.min(3, village.explored + 1)} / 3</p>
          <h2 id="realm-explore">{c.explore}</h2><ExplorationArtwork scene="woods" description={c.forestArtwork}/><p>{c.explorationHelp}</p><progress aria-label={c.region} value={village.explored} max={3}/><p id="expedition-reason">{c.reasons[expeditionReason]}</p></div>
          {village.explored < 3 && <div><fieldset><legend>{c.reward}</legend>{(['gather', 'survey'] as Route[]).map(choice => <label className="realm-route" key={choice}><input type="radio" name="route" checked={route === choice} onChange={() => setRoute(choice)}/><span><strong>{c[choice]}</strong><small>{choice === 'gather' ? c.gatherHelp : c.surveyHelp}</small></span></label>)}</fieldset>
            <ResourceLine stock={expeditionReward(village.explored, route)} copy={c}/><h3>{c.price}</h3><ResourceLine stock={expeditionCost(village.explored)} copy={c}/>
            <button className="realm-primary" aria-describedby="expedition-reason" disabled={expeditionReason !== 'ready'} onClick={() => { void change(current => explore(current, route), c.departed); }}>{c.depart}</button></div>}
        </section>
        <details className="realm-rules"><summary>{c.rules}</summary><p>{c.rulesText}</p><p>{c.undoPolicy}</p></details>
        </fieldset>
        <div className="realm-isolation"><p>{auth.session ? accountCopy[locale].isolated : c.isolated}</p><button disabled={paused} onClick={() => resetDialog.current?.showModal()}>{c.reset}</button></div>
      </main>
    </div>
    <AppFooter locale={locale} createdByLabel={messages[locale].footer.createdBy} motto={messages[locale].footer.motto}/>
    <dialog className="realm-reset" ref={resetDialog} aria-labelledby="realm-reset-heading" aria-describedby="realm-reset-description"><h2 id="realm-reset-heading">{c.resetConfirm}</h2><p id="realm-reset-description">{auth.session ? accountCopy[locale].reset : persistenceCopy[locale].reset}</p><form method="dialog"><button autoFocus>{c.cancel}</button><button disabled={paused} onClick={() => { void change(initialRealm, c.restored, true).then(next => { if (next) { setSelected('hall'); setRoute('gather'); } }); }}>{c.confirm}</button></form></dialog>
  </div>;
}
