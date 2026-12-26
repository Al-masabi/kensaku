import { useTranslation } from "react-i18next";
import { Home, Search, Settings as SettingsIcon } from "lucide-react";

/* Bottom navigation for the phone build (ANDROID_PLAN.md §5 row 62: a
   touch-first shell, not a shrunken desktop window).

   Three destinations, all inside the thumb zone, each one a full-height tap
   target rather than a 32 px desktop control. The desktop gets none of this:
   it has a keyboard, a title bar and a status line with key hints; a phone has
   a thumb, no hover, and a gesture bar at the bottom that the native window
   already pads for — so this bar sits flush against the edge on purpose. */

export type PhoneTab = "home" | "search" | "settings";

interface PhoneNavProps {
  /** Which destination the app is showing right now. */
  active: PhoneTab;
  onHome: () => void;
  onSearch: () => void;
  onSettings: () => void;
}

export function PhoneNav({ active, onHome, onSearch, onSettings }: PhoneNavProps) {
  const { t } = useTranslation("common");
  const items: { tab: PhoneTab; label: string; Icon: typeof Home; onClick: () => void }[] = [
    { tab: "home", label: t("nav.home"), Icon: Home, onClick: onHome },
    { tab: "search", label: t("nav.search"), Icon: Search, onClick: onSearch },
    { tab: "settings", label: t("nav.settings"), Icon: SettingsIcon, onClick: onSettings },
  ];

  return (
    <nav aria-label={t("nav.label")} className="phone-nav">
      {items.map(({ tab, label, Icon, onClick }) => (
        <button
          key={tab}
          type="button"
          onClick={onClick}
          aria-current={active === tab ? "page" : undefined}
          data-tab={tab}
          className="phone-nav-item"
        >
          <Icon className="h-5 w-5" strokeWidth={1.75} aria-hidden="true" />
          <span>{label}</span>
        </button>
      ))}
    </nav>
  );
}
