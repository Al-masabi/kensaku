import { useCallback, useEffect, useState } from "react";
import { invoke } from "@tauri-apps/api/core";
import { useTranslation } from "react-i18next";
import { ShieldCheck, ShieldAlert, LoaderCircle } from "lucide-react";
import { isAndroid } from "../lib/platform";

export interface StorageStatus {
  /** "all-files" (API 30+), "legacy" (API 24–29), or "desktop". */
  mode: string;
  granted: boolean;
}

/* Android-only storage scope banner (ANDROID_PLAN.md §3 "Phase 2 notes" —
   the sideload permission flow). Shows the current storage scope and opens
   the system screen where "All files access" is granted. Renders nothing on
   desktop, where the app has direct filesystem access. */
export function StorageScope({ compact = false }: { compact?: boolean }) {
  const { t } = useTranslation("setup");
  const [status, setStatus] = useState<StorageStatus | null>(null);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);

  const refresh = useCallback(async () => {
    try {
      setStatus(await invoke<StorageStatus>("storage_status"));
      setError(null);
    } catch (err) {
      setError(String(err));
    }
  }, []);

  useEffect(() => {
    if (isAndroid()) void refresh();
  }, [refresh]);

  if (!isAndroid()) return null;

  const grant = async () => {
    setBusy(true);
    try {
      // Resolves with the fresh status when the user returns from the
      // system "All files access" / app-details screen.
      setStatus(await invoke<StorageStatus>("request_storage"));
      setError(null);
    } catch (err) {
      setError(String(err));
    } finally {
      setBusy(false);
    }
  };

  const granted = status?.granted ?? false;
  const modeLabel = granted
    ? status?.mode === "all-files"
      ? t("storage.grantedAllFiles")
      : t("storage.grantedLegacy")
    : t("storage.notGranted");

  return (
    <div
      className={`flex shrink-0 items-start gap-2.5 rounded-control px-3 py-2.5 text-[12px] ${
        granted ? "bg-success/10 text-fg" : "bg-accent-soft text-fg"
      }`}
    >
      {granted ? (
        <ShieldCheck className="mt-0.5 h-4 w-4 shrink-0 text-success" strokeWidth={2} />
      ) : (
        <ShieldAlert className="mt-0.5 h-4 w-4 shrink-0 text-muted" strokeWidth={2} />
      )}
      <div className="min-w-0 flex-1 space-y-1">
        {!compact && <p className="font-medium">{t("storage.title")}</p>}
        <p className="text-muted">{granted ? modeLabel : t("storage.lead")}</p>
        {!granted && (
          <button
            type="button"
            onClick={grant}
            disabled={busy}
            className="btn btn-primary mt-1 h-9 px-4"
          >
            {busy && <LoaderCircle className="h-4 w-4 animate-spin" />}
            {t("storage.grant")}
          </button>
        )}
        {error && <p className="break-words text-danger">{t("storage.grantError", { error })}</p>}
      </div>
    </div>
  );
}
