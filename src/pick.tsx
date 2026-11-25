import { Grid, ActionPanel, Action, Alert, confirmAlert, showToast, Toast, closeMainWindow, environment } from "@vicinae/api";
import { readdirSync, readFileSync, existsSync, mkdirSync, writeFileSync, rmSync } from "fs";
import { join } from "path";
import { homedir } from "os";
import { spawn } from "child_process";
import { useState } from "react";
import { findWorkshopPath } from "./steam";
import { checkDependencies } from "./dependencies";

const SCRIPT = join(environment.assetsPath, "wpengine-pick.sh");
const PERFORMANCE_STATE = join(homedir(), ".cache", "wpengine-performance");

type Wallpaper = { id: string; dir: string; title: string; preview: string };

function loadWallpapers(): Wallpaper[] {
  const out: Wallpaper[] = [];
  const workshop = findWorkshopPath();
  if (!workshop) return out;
  let ids: string[] = [];
  try { ids = readdirSync(workshop); } catch { return out; }

  for (const id of ids) {
    const dir = join(workshop, id);
    try {
      const raw = readFileSync(join(dir, "project.json"), "utf8").replace(/^\uFEFF/, "");
      const pj = JSON.parse(raw);
      let preview = pj.preview ? join(dir, pj.preview) : "";
      if (!preview || !existsSync(preview)) {
        const f = readdirSync(dir).find((n) => n.startsWith("preview."));
        if (!f) continue;
        preview = join(dir, f);
      }
      out.push({ id, dir, title: pj.title || id, preview });
    } catch {
      continue;
    }
  }
  return out.sort((a, b) => a.title.localeCompare(b.title));
}

type PerformanceMode = "potato" | "low" | "medium" | "high";

function loadPerformance(): PerformanceMode {
  try {
    const saved = readFileSync(PERFORMANCE_STATE, "utf8").trim();
    if (saved === "potato" || saved === "low" || saved === "high") return saved;
  } catch {}
  return "medium";
}

function performanceLabel(mode: PerformanceMode) {
  return mode === "potato" ? "Potato · Still image" : mode === "low" ? "Low · 15 FPS" : mode === "high" ? "High · 60 FPS" : "Medium · 30 FPS";
}

async function apply(w: Wallpaper, mode: "duplicate" | "extend", performance: PerformanceMode) {
  if (!(await checkDependencies())) return;
  spawn(SCRIPT, ["--apply", w.dir, mode, performance], { detached: true, stdio: "ignore" }).unref();
  await showToast({ style: Toast.Style.Success, title: `Applying ${w.title}`, message: `${mode === "extend" ? "Spanning" : "Duplicating"} monitors · ${performanceLabel(performance)}` });
  await closeMainWindow();
}

export default function Command() {
  const [items, setItems] = useState(loadWallpapers);
  const [performance, setPerformance] = useState<PerformanceMode>(loadPerformance);

  async function remove(w: Wallpaper) {
    if (!/^\d+$/.test(w.id)) {
      await showToast({ style: Toast.Style.Failure, title: "Cannot remove wallpaper", message: "Invalid Workshop item ID" });
      return;
    }
    const steam = spawn("steam", [`steam://url/CommunityFilePage/${w.id}`], { detached: true, stdio: "ignore" });
    steam.on("error", (error) => showToast({ style: Toast.Style.Failure, title: "Could not open Steam", message: error.message }));
    steam.unref();
    const confirmed = await confirmAlert({ title: `Remove ${w.title}?`, message: "Unsubscribe on the Steam Workshop page first, then confirm to delete the local files.", primaryAction: { title: "I unsubscribed — delete files", style: Alert.ActionStyle.Destructive } });
    if (!confirmed) return;
    try {
      rmSync(w.dir, { recursive: true, force: true });
      setItems((current) => current.filter((item) => item.id !== w.id));
      await showToast({ style: Toast.Style.Success, title: "Wallpaper removed", message: w.title });
    } catch (error) {
      await showToast({ style: Toast.Style.Failure, title: "Could not delete wallpaper", message: String(error) });
    }
  }

  function updatePerformance(value: string) {
    const mode: PerformanceMode = value === "potato" || value === "low" || value === "high" ? value : "medium";
    mkdirSync(join(homedir(), ".cache"), { recursive: true });
    writeFileSync(PERFORMANCE_STATE, `${mode}\n`);
    setPerformance(mode);
    showToast({ style: Toast.Style.Success, title: `Performance set to ${performanceLabel(mode)}` });
  }

  return (
    <Grid columns={4} aspectRatio="16/9" fit={"fill" as Grid.Props["fit"]} searchBarPlaceholder="Search wallpapers..."
      searchBarAccessory={
        <Grid.Dropdown tooltip="Wallpaper performance" value={performance} onChange={updatePerformance}>
          <Grid.Dropdown.Item title="Potato · Still image" value="potato" />
          <Grid.Dropdown.Item title="Low · 15 FPS" value="low" />
          <Grid.Dropdown.Item title="Medium · 30 FPS" value="medium" />
          <Grid.Dropdown.Item title="High · 60 FPS" value="high" />
        </Grid.Dropdown>
      }>
      {items.map((w) => (
        <Grid.Item
          key={w.id}
          title={w.title}
          keywords={[w.id]}
          content={{ source: w.preview }}
          actions={
            <ActionPanel>
              <Action title="Set Wallpaper on All Monitors" onAction={() => apply(w, "duplicate", performance)} />
              <Action title="Extend Across All Monitors" onAction={() => apply(w, "extend", performance)} />
              <Action title="Remove Wallpaper" onAction={() => remove(w)} />
            </ActionPanel>
          }
        />
      ))}
    </Grid>
  );
}
