"""Pack chapter textures into lifecycle-bucketed atlases (schemaVersion 2) and extract slices."""

import io
import json
from collections import defaultdict
from pathlib import Path, PurePosixPath

from PIL import Image, UnidentifiedImageError
from rectpack import MaxRectsBssf, newPacker

from emblem_dev.content.assets import (
    texture_import_parameters,
    texture_import_settings,
)

ATLAS_SIZE = 1024
ATLAS_SCHEMA_VERSION = 2
BUCKETS = ("ui", "map_units", "story", "battle")
STANDALONE_TEXTURES = ("icon.png", "tileset.png")
DEFAULT_IMPORT_PARAMETERS = {"compress/mode": "0"}


def _png(path: Path) -> Image.Image:
    try:
        with Image.open(path) as image:
            if image.format != "PNG" or set(image.info) - {"transparency"}:
                raise ValueError(f"Unsupported PNG metadata: {path}")
            return image.convert("RGBA")
    except (OSError, UnidentifiedImageError) as error:
        raise ValueError(f"Invalid PNG: {path}") from error


def _encoded(image: Image.Image) -> bytes:
    output = io.BytesIO()
    image.save(output, format="PNG")
    return output.getvalue()


def _json(value) -> bytes:
    return (json.dumps(value, ensure_ascii=False, indent=2) + "\n").encode()


def _used_rect(image: Image.Image) -> list[int]:
    bbox = image.getchannel("A").getbbox()
    if bbox is None:
        return [0, 0, 0, 0]
    left, upper, right, lower = bbox
    return [left, upper, right - left, lower - upper]


def _collect_catalog_textures(value, base: str, game: Path, out: set[Path]) -> None:
    if isinstance(value, dict):
        for key, item in value.items():
            if key == "source":
                continue
            _collect_catalog_textures(item, base, game, out)
    elif isinstance(value, list):
        for item in value:
            _collect_catalog_textures(item, base, game, out)
    elif isinstance(value, str) and value.endswith(".png"):
        logical = value if value.startswith("res://") else (base + value if base else "")
        if logical.startswith("res://"):
            out.add((game / logical[6:]).resolve())


def _catalog_buckets(chapter: Path, game: Path) -> dict[Path, str]:
    catalog_path = chapter / "generated/library/catalog.json"
    if not catalog_path.is_file():
        return {}
    catalog = json.loads(catalog_path.read_text(encoding="utf-8"))
    if not isinstance(catalog, dict):
        return {}
    base = catalog.get("textureBase", "")
    if not isinstance(base, str):
        base = ""
    section_buckets = (
        (("appearancePool", "profiles"), "battle"),
        (
            (
                "storyCommon",
                "archetypes",
                "sceneEffects",
                "scenePalettes",
                "mapEffects",
                "scenes",
            ),
            "story",
        ),
        (("mapAnimationPool",), "map_units"),
        (("interface",), "ui"),
    )
    mapping: dict[Path, str] = {}
    for sections, bucket in section_buckets:
        paths: set[Path] = set()
        for section in sections:
            if section in catalog:
                _collect_catalog_textures(catalog[section], base, game, paths)
        for path in paths:
            mapping[path] = bucket
    return mapping


def _classify_bucket(path: Path, generated: Path, catalog_map: dict[Path, str]) -> str:
    if path in catalog_map:
        return catalog_map[path]
    rel = PurePosixPath(path.relative_to(generated).as_posix())
    parts = rel.parts
    if "map_units" in parts:
        return "map_units"
    if "ui" in parts:
        return "story" if path.name.startswith("portrait") else "ui"
    if any(seg in parts for seg in ("story", "backgrounds", "clips", "effects")) or (
        path.name.startswith("portrait")
    ):
        return "story"
    return "battle"


def _apply(writes: dict[Path, bytes], deletes: set[Path]) -> None:
    """Restore exact input bytes if an ordinary write or delete fails."""
    touched = set(writes) | deletes
    before = {path: path.read_bytes() if path.exists() else None for path in touched}
    existing_directories = {path.parent for path in writes if path.parent.exists()}
    try:
        for path, content in writes.items():
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(content)
        for path in deletes:
            path.unlink()
    except BaseException:
        for path, content in before.items():
            if content is None:
                path.unlink(missing_ok=True)
            else:
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_bytes(content)
        for directory in sorted(
            {path.parent for path in writes}, key=lambda path: -len(path.parts)
        ):
            if (
                directory not in existing_directories
                and directory.is_dir()
                and not any(directory.iterdir())
            ):
                directory.rmdir()
        raise


def pack_chapter(chapter: Path) -> dict:
    """Pack chapter generated PNGs into lifecycle-bucketed schemaVersion 2 atlases."""
    chapter = chapter.resolve()
    generated = chapter / "generated"
    atlas = generated / "atlas"
    if atlas.exists():
        raise ValueError("Chapter is already packed or atlas directory is occupied")
    # Application icon and shared map tileset remain standalone physical textures.
    standalone = {generated / name for name in STANDALONE_TEXTURES}
    images = sorted(path for path in generated.rglob("*.png") if path not in standalone)
    if not images:
        raise ValueError("No generated textures to pack")
    game = chapter.parents[1]
    catalog_map = _catalog_buckets(chapter, game)
    bucket_groups: dict[str, dict[tuple[tuple[str, str], ...], list[tuple[Path, Image.Image]]]] = {
        bucket: defaultdict(list) for bucket in BUCKETS
    }
    for path in images:
        image = _png(path)
        if image.width >= ATLAS_SIZE or image.height >= ATLAS_SIZE:
            raise ValueError(f"Texture is too large for an atlas: {path}")
        settings = texture_import_parameters(path, DEFAULT_IMPORT_PARAMETERS)
        parameters = dict(settings)
        if (
            parameters.get("compress/mode", "0") != "0"
            or parameters.get("mipmaps/generate", "false") != "false"
            or parameters.get("process/size_limit", "0") != "0"
        ):
            raise ValueError(f"Unsupported atlas import settings: {path}")
        bucket = _classify_bucket(path, generated, catalog_map)
        bucket_groups[bucket][settings].append((path, image))

    atlases: dict[str, list[int]] = {}
    textures: dict[str, dict] = {}
    writes: dict[Path, bytes] = {}
    for bucket in BUCKETS:
        pages: list[tuple[tuple[tuple[str, str], ...], list[tuple[Path, Image.Image]], object]] = []
        for settings, group in sorted(bucket_groups[bucket].items()):
            packer = newPacker(pack_algo=MaxRectsBssf, rotation=False)
            for index, (_, image) in enumerate(group):
                packer.add_rect(image.width + 1, image.height + 1, rid=index)
            for _ in group:
                packer.add_bin(ATLAS_SIZE, ATLAS_SIZE)
            packer.pack()
            if sum(len(b) for b in packer) != len(group):
                raise ValueError("Some textures could not be packed")
            for packed in packer:
                pages.append((settings, group, packed))
        if not pages:
            continue
        multi_page = len(pages) > 1
        for page_index, (settings, group, packed) in enumerate(pages):
            width = max(rect.x + rect.width for rect in packed)
            height = max(rect.y + rect.height for rect in packed)
            canvas = Image.new("RGBA", (width, height))
            name = f"atlas_{bucket}_{page_index}.png" if multi_page else f"atlas_{bucket}.png"
            target = atlas / name
            atlas_res = "res://" + target.relative_to(game).as_posix()
            atlases[atlas_res] = [width, height]
            for rect in packed:
                path, image = group[rect.rid]
                canvas.paste(image, (rect.x, rect.y))
                logical = "res://" + path.relative_to(game).as_posix()
                textures[logical] = {
                    "texture": atlas_res,
                    "region": [rect.x, rect.y, image.width, image.height],
                    "usedRect": _used_rect(image),
                }
            writes[target] = _encoded(canvas)
            atlas_settings = dict(settings)
            # Godot's border repair changes transparent RGB across adjacent tiles.
            # The game uses nearest filtering, so preserve the original RGBA bytes.
            atlas_settings["process/fix_alpha_border"] = "false"
            writes[Path(str(target) + ".import")] = texture_import_settings(
                tuple(sorted(atlas_settings.items()))
            )

    manifest = {
        "schemaVersion": ATLAS_SCHEMA_VERSION,
        "atlases": dict(sorted(atlases.items())),
        "textures": dict(sorted(textures.items())),
    }
    writes[atlas / "manifest.json"] = _json(manifest)
    deletes = set(images)
    deletes.update(p for path in images if (p := Path(str(path) + ".import")).exists())
    _apply(writes, deletes)
    return {"textures": len(images), "atlases": len(atlases)}


def _region(
    game: Path,
    atlas_dir: Path,
    atlases: dict,
    definition: dict,
    images: dict[Path, Image.Image],
) -> Image.Image:
    if not isinstance(definition, dict):
        raise ValueError("Invalid atlas texture definition")
    target = definition.get("texture", "")
    if not isinstance(target, str) or not target.startswith("res://"):
        raise ValueError("Invalid atlas reference")
    raw_path = game / target[6:]
    if raw_path.is_symlink():
        raise ValueError("Atlas reference must not be a symlink")
    path = raw_path.resolve()
    if path.parent != atlas_dir or path.suffix != ".png" or not path.is_file():
        raise ValueError("Atlas reference is outside the chapter atlas directory")
    if target != "res://" + path.relative_to(game).as_posix():
        raise ValueError("Atlas reference path is not canonical")
    if target not in atlases:
        raise ValueError("Atlas reference is not declared in manifest atlases")
    declared_size = atlases[target]
    if (
        not isinstance(declared_size, list)
        or len(declared_size) != 2
        or any(type(v) is not int or v <= 0 for v in declared_size)
    ):
        raise ValueError("Invalid declared atlas dimensions")
    if path not in images:
        images[path] = _png(path)
    atlas_image = images[path]
    if [atlas_image.width, atlas_image.height] != declared_size:
        raise ValueError("Atlas image dimensions disagree with manifest")
    region = definition.get("region")
    if not isinstance(region, list) or len(region) != 4 or any(type(v) is not int for v in region):
        raise ValueError("Invalid atlas region")
    x, y, width, height = region
    if (
        x < 0
        or y < 0
        or width <= 0
        or height <= 0
        or x + width > atlas_image.width
        or y + height > atlas_image.height
    ):
        raise ValueError("Atlas region is out of bounds")
    return atlas_image.crop((x, y, x + width, y + height))


def extract_texture(chapter: Path, logical: str, output: Path) -> None:
    """Export one logical texture from the chapter atlas without overwriting output."""
    chapter = chapter.resolve()
    atlas = (chapter / "generated/atlas").resolve()
    manifest = json.loads((atlas / "manifest.json").read_text(encoding="utf-8"))
    if (
        not isinstance(manifest, dict)
        or manifest.get("schemaVersion") != ATLAS_SCHEMA_VERSION
        or not isinstance(manifest.get("atlases"), dict)
        or not isinstance(manifest.get("textures"), dict)
    ):
        raise ValueError("Invalid atlas manifest")
    if logical not in manifest["textures"]:
        raise ValueError(f"Unknown atlas texture: {logical}")
    image = _region(
        chapter.parents[1],
        atlas,
        manifest["atlases"],
        manifest["textures"][logical],
        {},
    )
    output = output.resolve()
    output.parent.mkdir(parents=True, exist_ok=True)
    with output.open("xb") as stream:
        stream.write(_encoded(image))
