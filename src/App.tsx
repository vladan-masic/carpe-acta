import { FocusProvider } from "./tasks/focus/FocusProvider";
import { FocusBar } from "./tasks/focus/FocusBar";
import { HandwrittenNote } from "./components/HandwrittenNote";
import { SectionIcon } from "./components/SectionIcon";
import { HelpfulActionPicker } from "./components/HelpfulActionPicker";
import { PersonalBest } from "./components/PersonalBest";
import { CategoryExploration } from "./components/CategoryExploration";
import { ReturnMessage } from "./components/ReturnMessage";
import { PersonalMilestones } from "./components/PersonalMilestones";
import { WeeklyGoal } from "./components/WeeklyGoal";
import { CompletionFeedback } from "./components/CompletionFeedback";
import { HelpMeStart } from "./components/HelpMeStart";
import { TipLibrary } from "./components/TipLibrary";
import { helpMeStartMessages } from "./i18n/helpMeStart";
import { useTipSelection } from "./hooks/useTipSelection";
import { progressMessages } from "./i18n/progress";
import { ProgressView } from "./components/ProgressView";
import { useEffect, useMemo, useState } from "react";
import {
  CategoryFilter,
  type CategoryFilterValue,
} from "./components/CategoryFilter";
import { AppFooter } from "./components/AppFooter";
import { NavigationIcon } from "./components/NavigationIcon";
import { AppToolbar } from "./components/AppToolbar";
import { BackToTop } from "./components/BackToTop";
import { BrandEmblem } from "./components/BrandEmblem";
import { DailyQuest } from "./components/DailyQuest";
import { ThemeSelector } from "./components/ThemeSelector";
import { LanguageSelector } from "./components/LanguageSelector";
import { TipCard } from "./components/TipCard";
import { ActionTimer } from "./components/ActionTimer";
import { CompletionUndoNotice } from "./components/CompletionUndoNotice";
import { tips } from "./data/tips";
import { getInitialLocale, persistLocale } from "./i18n/locales";
import { messages } from "./i18n/messages";
import { localizeTip } from "./i18n/localizeTip";
import { getDailyQuest } from "./utils/tips";
import { useTipCompletion } from "./hooks/useTipCompletion";
import { useFavorites } from "./hooks/useFavorites";
import { FavoriteButton } from "./components/FavoriteButton";
import { FavoriteTips } from "./components/FavoriteTips";
import type { CategoryId, LocalizedTip } from "./types/tip";
import { completionMessages } from "./i18n/completions";
import { useAuth } from "./hooks/useAuth";
import { favoritesMessages } from "./i18n/favorites";
import { AuthPanel } from "./components/AuthPanel";
import { BrowserImport } from "./components/BrowserImport";
import { storageMessages } from "./i18n/storage";
import heroPath from "./assets/illustrations/hero-path-720.webp";
import heroPathLarge from "./assets/illustrations/hero-path-1200.webp";

export function App() {
  const dailyQuest = useMemo(() => getDailyQuest(tips), []);
  const categoryIds = useMemo(
    () => Array.from(new Set(tips.map((tip) => tip.categoryId))),
    [],
  );

  const [locale, setLocale] = useState(getInitialLocale);
  const [timerAttempt, setTimerAttempt] = useState(0);
  const [explorationOpen, setExplorationOpen] = useState(false);
  const [libraryRequest, setLibraryRequest] = useState<{ category: CategoryId; id: number } | null>(null);
  const [libraryOpen, setLibraryOpen] = useState(false);
  const selection = useTipSelection();
  const { activeTip, category: selectedCategory } = selection;
  const startCopy = helpMeStartMessages[locale];
  const auth = useAuth();
  const completion = useTipCompletion(auth, explorationOpen);
  const completionCopy = completionMessages[locale];
  const favorites = useFavorites(auth);
  const favoritesCopy = favoritesMessages[locale];
  const storageCopy = storageMessages[locale];
  const storageLabel = auth.loading ? storageCopy.checking : auth.session ? storageCopy.account : storageCopy.browser;

  const copy = messages[locale];
  const localizedTips = useMemo(
    () => tips.map((tip) => localizeTip(tip, locale)),
    [locale],
  );
  const favoriteTips = useMemo(() => {
    const byId = new Map<string, LocalizedTip>(localizedTips.map((tip) => [tip.id, tip]));
    return favorites.ids.flatMap((id) => {
      const tip = byId.get(id);
      return tip ? [tip] : [];
    });
  }, [favorites.ids, localizedTips]);
  const localizedDailyQuest = useMemo(
    () => localizeTip(dailyQuest, locale),
    [dailyQuest, locale],
  );
  const localizedActiveTip = useMemo(
    () => localizeTip(activeTip, locale),
    [activeTip, locale],
  );
  const categoryOptions = useMemo(
    () => [
      { id: "all" as const, label: copy.generator.allCategories },
      ...categoryIds.map((categoryId) => ({
        id: categoryId,
        label: copy.categories[categoryId],
      })),
    ],
    [categoryIds, copy],
  );

  useEffect(() => {
    persistLocale(locale);
    document.documentElement.lang = locale;
    document
      .querySelector<HTMLMetaElement>('meta[name="description"]')
      ?.setAttribute("content", copy.metadata.description);
  }, [copy.metadata.description, locale]);

  function handleGenerateTip() {
    selection.generate();
    resetAttempt();
  }

  function resetAttempt() {
    completion.reset();
    setTimerAttempt((current) => current + 1);
  }

  function handleCategoryChange(category: CategoryFilterValue) {
    selection.selectCategory(category);
    resetAttempt();
  }

  function handleOpenTip(tip: LocalizedTip) {
    const original = tips.find((entry) => entry.id === tip.id);
    if (!original) return;
    selection.openTip(original);
    resetAttempt();
    requestAnimationFrame(() => {
      const heading = document.getElementById("active-tip-title");
      heading?.focus({ preventScroll: true });
      heading?.scrollIntoView({
        block: "start",
        behavior: window.matchMedia("(prefers-reduced-motion: reduce)").matches ? "instant" : "smooth",
      });
    });
  }

  function openLibrarySearch() {
    setLibraryOpen(true);
    requestAnimationFrame(() => {
      const search = document.getElementById("tip-library-search");
      search?.focus({ preventScroll: true });
      search?.scrollIntoView({ block: "center" });
    });
  }

  function renderFavoriteButton(tip: LocalizedTip) {
    return (
      <FavoriteButton
        selected={favorites.ids.includes(tip.id)}
        disabled={favorites.disabled}
        title={tip.title}
        labels={copy.favorites}
        onToggle={() => favorites.toggle(tip.id)}
      />
    );
  }

  return (
    <FocusProvider client={auth.client} scope={auth.loading||auth.error?null:auth.session?.user.id??'guest'}>
      <main className="app-shell" id="page-top" tabIndex={-1}>
        <AppToolbar label={copy.menuLabel} navigation={
          <nav className="section-navigation" aria-label={copy.navigation.label}>
            <a href="#tip-generator"><NavigationIcon destination="start" />{copy.navigation.start}</a>
            <a href="/tasks">{locale === "en" ? "My Tasks" : "Moji zadaci"}</a>
            <a href="/realm">{locale === "en" ? "The Realm" : "Kraljevstvo"}</a>
            <a href="#tip-library-title" onClick={(event) => {
              event.preventDefault();
              openLibrarySearch();
            }}><NavigationIcon destination="library" />{copy.navigation.browse}</a>
            <a href="#completed-actions-title"><NavigationIcon destination="progress" />{copy.navigation.progress}</a>
            <a href="#favorites-title"><NavigationIcon destination="favorites" />{copy.favorites.title} ({favoriteTips.length})</a>
          </nav>
        }>
          <button className="toolbar-search secondary-button" data-toolbar-dismiss type="button" onClick={openLibrarySearch}
            aria-label={locale === "en" ? "Search tips" : "Pretraži savete"}
            title={locale === "en" ? "Search tips" : "Pretraži savete"}>
            <svg aria-hidden="true" width="20" height="20" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.75" strokeLinecap="round"><circle cx="10.5" cy="10.5" r="6.5" /><path d="m16 16 5 5" /></svg>
          </button>
          <ThemeSelector locale={locale} />
          <LanguageSelector
            ariaLabel={copy.languageSelectorLabel}
            locale={locale}
            onSelectLocale={setLocale}
          />
          <AuthPanel locale={locale} auth={auth} imports={<>
            <BrowserImport locale={locale} title={storageCopy.favorites} label={favoritesCopy.import}
              count={favorites.browserCount} canImport={favorites.canImport}
              copied={!favorites.canImport && !favorites.disabled && favorites.browserCount !== null && favorites.browserCount > 0}
              busy={favorites.busy} disabled={favorites.disabled} error={favorites.error}
              onImport={favorites.importGuest} onRefresh={favorites.refresh} />
            <BrowserImport locale={locale} title={storageCopy.history} label={completionCopy.import}
              count={completion.browserCount} canImport={completion.canImport} copied={false}
              success={completion.imported ? completionCopy.imported : undefined}
              busy={completion.busy} disabled={completion.busy} error={completion.error}
              onImport={completion.importGuest} onRefresh={completion.refresh} />
          </>} />
        </AppToolbar>

        <section className="hero-section" aria-labelledby="brand-title">
          <div className="hero-copy">
            <div className="hero-message">
              <p className="eyebrow">{copy.hero.eyebrow}</p>
              <div className="hero-brand">
                <BrandEmblem variant="hero" />
                <h1 id="brand-title">
                  Carpe Acta
                </h1>
              </div>
              <p className="hero-promise">{copy.hero.promise}<br /><em>{copy.hero.promiseAccent}</em></p>
              <p className="hero-lede">{copy.hero.lede}</p>
            </div>
            <a className="hero-start" href="#tip-generator" onClick={() => {
              document.getElementById("tip-generator")?.focus({ preventScroll: true });
            }}>{copy.hero.action}<svg viewBox="0 0 24 24" width="20" height="20" fill="none" stroke="currentColor" strokeWidth="1.6" aria-hidden="true"><path d="M4 12h15m-6-6 6 6-6 6" /></svg></a>
            <picture className="hero-art" aria-hidden="true">
              <img src={heroPath} srcSet={`${heroPath} 720w, ${heroPathLarge} 1200w`}
                sizes="100vw"
                width="720" height="360" alt="" loading="eager" decoding="async" />
            </picture>
          </div>

          <DailyQuest locale={locale}
            label={copy.dailyQuestLabel}
            quest={localizedDailyQuest}
            favoriteButton={renderFavoriteButton(localizedDailyQuest)}
          />
        </section>

        <section className="generator-section" aria-labelledby="tip-generator">
          <div className="section-heading">
            <HandwrittenNote locale={locale} placement="generator" />
            <p className="eyebrow">{selection.helping ? startCopy.title : copy.generator.eyebrow}</p>
            <h2 id="tip-generator" tabIndex={-1}><SectionIcon section="generate" />{selection.helping ? startCopy.title : copy.generator.title}</h2>
          </div>

          <div className="action-entry-controls">
          <button type="button" className="secondary-button" onClick={() => {
            if (selection.helping) selection.leave(); else selection.start();
            resetAttempt();
          }}>{selection.helping ? startCopy.back : startCopy.title}</button>
          {!auth.loading && !completion.busy && !completion.error && completion.progress && <HelpfulActionPicker
            key={auth.session?.user.id ?? "guest"} entries={completion.progress.helpful}
            tips={localizedTips} locale={locale} onTry={handleOpenTip} />}
          </div>

          {selection.helping ? <HelpMeStart locale={locale} selected={selection.barrier}
            timeBudget={selection.timeBudget} hasSuggestion={selection.hasSuggestion}
            onTimeSelect={(budget) => { selection.selectTimeBudget(budget); resetAttempt(); }} onSelect={(barrier) => {
            selection.selectBarrier(barrier);
            resetAttempt();
          }} /> : <CategoryFilter
            ariaLabel={copy.generator.categoriesLabel}
            moreLabel={copy.generator.moreCategories}
            lessLabel={copy.generator.fewerCategories}
            categories={categoryOptions}
            selectedCategory={selectedCategory}
            onSelectCategory={handleCategoryChange}
          />}

          <ReturnMessage key={`return-${auth.session?.user.id ?? "guest"}`} locale={locale} owner={auth.session?.user.id ?? null}
            ready={!auth.loading && !completion.busy && !completion.error && completion.progress !== null}
            latestId={completion.progress?.recent[0]?.id} latestAt={completion.progress?.recent[0]?.completedAt}
            completed={completion.status === "saved" || completion.status === "unsaved"} />
          {selection.hasSuggestion && <TipCard locale={locale}
            actionLabel={copy.generator.actionLabel}
            explanationLabel={copy.generator.explanationLabel}
            buttonLabel={selection.helping ? startCopy.another : copy.generator.generateButton}
            tip={localizedActiveTip}
            onGenerateTip={handleGenerateTip}
            completionCopy={selection.helping ? { ...copy.completion, next: startCopy.another } : copy.completion}
            completionStatus={completion.status}
            completionBusy={completion.busy}
            savingLabel={completionCopy.saving}
            failedLabel={completionCopy.failed}
            retryLabel={completionCopy.retry}
            onRetry={completion.retry}
            onComplete={() => completion.complete(activeTip.id)}
            favoriteButton={renderFavoriteButton(localizedActiveTip)}
            timer={completion.status === null && <ActionTimer key={`${activeTip.id}:${timerAttempt}`} minutes={activeTip.effortMinutes} locale={locale} />}
            extraActions={selection.helping && <button type="button" className="secondary-button"
              disabled={!selection.canGoSmaller} onClick={() => { selection.smaller(); resetAttempt(); }}>
              {startCopy.smaller}
            </button>}
            feedback={completion.completedRecord && <CompletionFeedback
              key={`${auth.session?.user.id ?? "guest"}:${completion.completedRecord.id}`}
              record={completion.completedRecord} owner={auth.session?.user.id ?? null}
              client={auth.client} locale={locale} onSaved={completion.refresh} disabled={completion.busy}
            />}
          />}
          <CompletionUndoNotice undo={completion.undo} locale={locale} busy={completion.busy}
            title={localizedTips.find((tip) => tip.id === completion.undo?.record.tipId)?.title ?? ""}
            onUndo={completion.undoCompletion} onDismiss={completion.dismissUndo} />
          {selection.helping && selection.hasSuggestion && !selection.canGoSmaller && <p className="help-start-minimum">{startCopy.shortest}</p>}
          <div className="favorites-storage-status" role="status" aria-atomic="true">
            {favorites.busy ? <p>{favoritesCopy.busy}</p> : favorites.error ? <p>{favoritesCopy.error}</p> : !favorites.persisted && <p>{copy.favorites.unsaved}</p>}
          </div>
        </section>

        <section className="favorites-section journey-section" aria-labelledby="completed-actions-title">
          <HandwrittenNote locale={locale} placement="journey" />
          <div className="section-heading">
            <h2 id="completed-actions-title" tabIndex={-1}><SectionIcon section="journey" />{progressMessages[locale].journey}</h2>
            <p className="journey-count">{completionCopy.title}{completion.count !== null ? ` (${completion.count})` : ""}</p>
            <p className="storage-description"><strong className="storage-label">{storageLabel}</strong>
              {!auth.loading && <span>{completion.signedIn ? storageCopy.accountHint : storageCopy.guestHint}</span>}
            </p>
          </div>
          <div role="status" aria-atomic="true">
            {completion.error && <p>{completionCopy.unavailable}</p>}
            {completion.guestUnreadable && <p>{completionCopy.unreadable}</p>}
            {completion.imported && <p>{completionCopy.imported}</p>}
          </div>
          {completion.signedIn && <div className="favorites-sync-controls completion-sync-controls">
            <button type="button" className="secondary-button" disabled={completion.busy} onClick={completion.refresh}>{completionCopy.refresh}</button>
          </div>}
          <ProgressView calendarHistory={completion.calendarHistory} progress={completion.progress} locale={locale} tips={localizedTips} busy={completion.busy} onTry={handleOpenTip} weeklyGoal={
            !auth.loading && completion.progress && <WeeklyGoal key={auth.session?.user.id ?? "guest"} client={auth.client} owner={auth.session?.user.id ?? null} progress={completion.progress} locale={locale} busy={completion.busy} />
          } exploration={
            <CategoryExploration locale={locale} open={explorationOpen} onOpenChange={setExplorationOpen} {...completion.exploration} onExplore={category => {
              setLibraryOpen(true);
              setLibraryRequest(previous => ({ category, id: (previous?.id ?? 0) + 1 }));
            }} />
          } achievements={
            <>
                <PersonalMilestones key={`milestones-${auth.session?.user.id ?? "guest"}`} {...completion.milestones} locale={locale} completionId={completion.completedRecord?.id ?? null} />
                <PersonalBest {...completion.personalBest} locale={locale} />
            </>
          } />
        </section>

        <FavoriteTips
          locale={locale}
          title={copy.favorites.title}
          onBrowse={() => {
            setLibraryOpen(true);
            requestAnimationFrame(() => {
              document.getElementById("tip-library-search")?.focus({ preventScroll: true });
              document.getElementById("tip-library-title")?.scrollIntoView({ block: "start" });
            });
          }}
          description={<span className="storage-description">
            <strong className="storage-label">{storageLabel}</strong>
            {!auth.loading && <span>{favorites.signedIn ? storageCopy.accountHint : favorites.persisted ? storageCopy.guestHint : copy.favorites.unsaved}</span>}
          </span>}
          disabled={favorites.disabled}
          loading={favorites.busy || favorites.error || (!favorites.persisted && favoriteTips.length === 0)}
          controls={favorites.signedIn && (
            <div className="favorites-sync-controls">
              <button type="button" className="secondary-button" disabled={favorites.busy} onClick={favorites.refresh}>{favoritesCopy.refresh}</button>
            </div>
          )}
          emptyMessage={copy.favorites.empty}
          openLabel={copy.favorites.open}
          actionLabel={copy.generator.actionLabel}
          labels={copy.favorites}
          tips={favoriteTips}
          onToggle={favorites.toggle}
          onOpen={handleOpenTip}
        />

        <TipLibrary categoryRequest={libraryRequest} tips={localizedTips} locale={locale} open={libraryOpen} onOpenChange={setLibraryOpen} renderFavoriteButton={renderFavoriteButton} onTry={handleOpenTip} />

      </main>

      <AppFooter
        locale={locale}
        createdByLabel={copy.footer.createdBy}
        motto={copy.footer.motto}
      />
      <BackToTop label={copy.footer.backToTop} />
      <FocusBar locale={locale}/>
    </FocusProvider>
  );
}
