import React, { useEffect, useRef } from "react";
import { useTranslation } from "react-i18next";
import { CATEGORY_CHIPS, categoryCounts } from "../lib/categories";
import { Facets, SearchResult } from "../types";
import { formatComma } from "../lib/format";

/* Category segments in one floating capsule. Click toggles include;
   Alt-click toggles exclude — and on a touch screen, where there is no Alt
   key, a long press does the same thing (ANDROID_PLAN.md §5 row 62: chips and
   facets must be usable without a keyboard). OR within the row, AND with the
   query. Empty categories step back instead of disappearing, so nothing
   reflows. */

/** A press this long means "exclude", not "include". Long enough to be a
 *  deliberate second gesture, short enough that a scrolling finger has already
 *  left the chip before it fires. */
export const LONG_PRESS_MS = 500;

interface CategoryChipsProps {
  results: SearchResult[];
  facets?: Facets;
  selected: Set<string>;
  excluded: Set<string>;
  onToggle: (id: string, alt: boolean) => void;
}

export const CategoryChips: React.FC<CategoryChipsProps> = ({ results, facets, selected, excluded, onToggle }) => {
  const { t } = useTranslation("search");
  const counts = facets ? { all: facets.all, recent: facets.recent, ...facets.types } : categoryCounts(results);
  const empty = selected.size === 0 && excluded.size === 0;
  const hasAny = results.length > 0;

  const press = useRef<{ timer: number | null; fired: boolean }>({ timer: null, fired: false });

  const cancel = () => {
    if (press.current.timer !== null) window.clearTimeout(press.current.timer);
    press.current.timer = null;
  };

  const start = (id: string) => {
    cancel();
    press.current.fired = false;
    press.current.timer = window.setTimeout(() => {
      press.current.timer = null;
      press.current.fired = true;
      onToggle(id, true);
    }, LONG_PRESS_MS);
  };

  useEffect(() => cancel, []);

  return (
    <div className="min-w-0 flex-1">
      <div className="control no-scrollbar inline-flex max-w-full items-center gap-0.5 overflow-x-auto rounded-control p-1">
        {CATEGORY_CHIPS.map((chip) => {
          const isExcluded = excluded.has(chip.id);
          const isSelected = chip.id === "all" ? empty : selected.has(chip.id);
          const count = counts[chip.id];
          const dim = hasAny && chip.id !== "all" && !count && !isSelected;
          return (
            <button
              key={chip.id}
              type="button"
              onPointerDown={() => start(chip.id)}
              onPointerUp={cancel}
              onPointerLeave={cancel}
              onPointerCancel={cancel}
              onClick={(e) => {
                // The long press already toggled this chip; the click that
                // follows it is the same gesture, not a second one.
                if (press.current.fired) {
                  press.current.fired = false;
                  return;
                }
                onToggle(chip.id, e.altKey);
              }}
              onClickCapture={cancel}
              title={isExcluded ? t("chips.excluded") : t("chips.includeHint")}
              aria-pressed={isSelected && !isExcluded}
              data-active={isSelected && !isExcluded}
              className={`seg !px-3 ${isExcluded ? "text-danger line-through" : ""} ${dim ? "opacity-40" : ""}`}
            >
              <span>{t(`categories.${chip.id}`)}</span>
              {hasAny && count != null && count > 0 && (
                <span className="t-meta text-[10px] text-subtle">{formatComma(count)}</span>
              )}
            </button>
          );
        })}
      </div>
    </div>
  );
};
