export type ProcrastimateConfig = {
  /** The ProcrastiMate web app whose `/feedback` popup opens. Defaults to `https://procrastimate.stf.lol`. */
  app?: string;
  /**
   * The project every post goes to, by id or by name (ignoring case). Someone else's project counts once its owner
   * shares it with the poster to edit, and a name matches the poster's own project first. Required: without it, the
   * first of `projects`.
   */
  project?: string;
  /**
   * The section of `project` every post goes to, by name (ignoring case), or the project's top without it. When the
   * poster's own project has no section by that name yet, posting creates it. A guest cannot add sections, so a shared
   * project lacking it gets the post at its top, or in the only section shared with the poster.
   */
  section?: string;
  /** @deprecated Name the one project in `project`. Without `project`, posts go to the first of these. */
  projects?: string[];
  /**
   * Another user's space (their ProcrastiMate user id) to find `project` in. Leave it out to match across the
   * signed-in user's own and edit-shared projects.
   */
  space?: string;
};

export const defaultProcrastimateApp = "https://procrastimate.stf.lol";

/** The one project posts go to: `project`, else the first of the deprecated `projects`. */
export const procrastimateProject = (config: ProcrastimateConfig) =>
  config.project?.trim() || config.projects?.find((name) => name.trim())?.trim();

export const procrastimateAppURL = (config: ProcrastimateConfig) =>
  (config.app ?? defaultProcrastimateApp).replace(/\/$/, "");

export type EncodedImage = { blob: Blob; width: number; height: number };

/**
 * A JPEG of the image no wider than `width` and no larger than `maxBytes`. ProcrastiMate's own clients fit the long
 * side. A full-length capture is many times taller than wide, so this fits the width, which keeps its text readable.
 */
async function jpeg(
  image: HTMLCanvasElement,
  width: number,
  maxBytes: number,
): Promise<EncodedImage> {
  for (
    let target = Math.min(width, image.width);
    target >= 64;
    target = Math.floor((target * 3) / 4)
  ) {
    const scaled = document.createElement("canvas");
    scaled.width = target;
    scaled.height = Math.max(1, Math.round((image.height * target) / image.width));
    const context = scaled.getContext("2d")!;
    context.imageSmoothingQuality = "high";
    context.drawImage(image, 0, 0, scaled.width, scaled.height);
    for (const quality of [0.8, 0.65, 0.5]) {
      const blob = await new Promise<Blob | null>((resolve) =>
        scaled.toBlob(resolve, "image/jpeg", quality),
      );
      if (blob && blob.size <= maxBytes)
        return { blob, width: scaled.width, height: scaled.height };
    }
  }
  throw new Error("The image could not be made small enough to upload.");
}

/** Encodes the full-size image and thumbnail JPEGs within ProcrastiMate's upload caps. */
export async function encodeTaskImages(
  image: HTMLCanvasElement,
): Promise<{ full: EncodedImage; thumb: EncodedImage }> {
  const full = await jpeg(image, 2048, 1_500_000);
  const thumb = await jpeg(image, 320, 200_000);
  return { full, thumb };
}
