import { useCallback, useEffect, useState } from "react";
import { invoke } from "@tauri-apps/api/core";
import { useTranslation } from "react-i18next";
import { RefreshCw } from "lucide-react";
import { Card } from "./kit";

export interface LeftOutGroup {
  reason:
    | "unreadable"
    | "app_data"
    | "hidden"
    | "excluded_name"
    | "sensitive"
    | "ignore_file"
    | "excluded_type"
    | "not_indexed_yet";
  files: number;
  folders: number;
  examples: string[];
}

export interface FolderReport {
  path: string;
  readable: boolean;
  complete: boolean;
  files: number;
  folders: number;
  left_out: LeftOutGroup[];
}

/* Which folders are watched, how much of each is in the index, and why the
   rest is not. Answers "why does it only see 7 files?". */
export function FolderCoverage() {
  const { t } = useTranslation("settings");
  const [folders, setFolders] = useState<FolderReport[] | null>(null);
  const [failed, setFailed] = useState(false);
  const [loading, setLoading] = useState(false);

  const load = useCallback(async () => {
    setLoading(true);
    try {
      setFolders(await invoke<FolderReport[]>("get_folder_report"));
      setFailed(false);
    } catch (err) {
      console.error("Folder report failed:", err);
      setFailed(true);
    } finally {
      setLoading(false);
    }
  }, []);

  useEffect(() => {
    load();
  }, [load]);

  const note = failed
    ? t("coverage.failed")
    : folders === null
      ? t("coverage.counting")
      : folders.length === 0
        ? t("coverage.none")
        : null;

  return (
    <Card title={t("coverage.title")}>
      <div className="flex items-center justify-between gap-3 border-b border-line bg-accent-soft px-4 py-2.5">
        <p className="text-[12px] text-muted">{t("coverage.hint")}</p>
        <button
          type="button"
          onClick={load}
          disabled={loading}
          className="btn btn-secondary h-8 shrink-0 px-3 text-[12px]"
        >
          <RefreshCw className={`h-3 w-3 ${loading ? "animate-spin" : ""}`} />
          {t("coverage.refresh")}
        </button>
      </div>
      {note && <p className="px-4 py-3 text-[12px] text-muted">{note}</p>}
      {!failed &&
        folders?.map((folder) => (
          <div key={folder.path} className="border-b border-line px-4 py-3 last:border-b-0">
            <p className="select-text break-all font-mono text-[12px] text-fg">{folder.path}</p>
            {folder.readable ? (
              <p className="mt-1 text-[12px] text-muted">
                {t("coverage.indexed", { files: folder.files, folders: folder.folders })}
              </p>
            ) : (
              <p className="mt-1 text-[12px] font-medium text-warning">
                {t("coverage.cannotRead")}
              </p>
            )}
            {!folder.complete && (
              <p className="mt-1 text-[12px] text-warning">{t("coverage.incomplete")}</p>
            )}
            <ul className="mt-2 space-y-2">
              {folder.left_out.map((group) => (
                <li key={group.reason} className="text-[12px]">
                  <div className="flex items-baseline justify-between gap-3">
                    <span className="text-fg">{t(`coverage.reason.${group.reason}`)}</span>
                    <span className="shrink-0 text-muted">
                      {/* A folder nobody may list has an unknown number of files. */}
                      {group.reason === "unreadable"
                        ? t("coverage.foldersOnly", { folders: group.folders })
                        : t("coverage.leftOut", { files: group.files, folders: group.folders })}
                    </span>
                  </div>
                  <p className="select-text break-all font-mono text-[11px] text-subtle">
                    {group.examples.join(", ")}
                  </p>
                </li>
              ))}
            </ul>
          </div>
        ))}
    </Card>
  );
}
