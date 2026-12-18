const fs = require("fs");
const path = require("path");
const crypto = require("crypto");
const multer = require("multer");

const UPLOADS_ROOT = path.join(__dirname, "..", "uploads");
const PROFILES_DIR = path.join(UPLOADS_ROOT, "profiles");
const MAX_PROFILE_IMAGE_BYTES = 5 * 1024 * 1024; // 5 MB
const ALLOWED_EXTENSIONS = new Set([".jpg", ".jpeg", ".png"]);
const ALLOWED_MIMES = new Set([
    "image/jpeg",
    "image/jpg",
    "image/pjpeg",
    "image/png",
    "application/octet-stream",
]);

function ensureProfilesDir() {
    fs.mkdirSync(PROFILES_DIR, { recursive: true });
}

ensureProfilesDir();

function normalizeExtension(originalname, mimetype) {
    const ext = path.extname(originalname || "").toLowerCase();
    if (ALLOWED_EXTENSIONS.has(ext)) {
        return ext === ".jpeg" ? ".jpg" : ext;
    }
    const mime = (mimetype || "").toLowerCase();
    if (mime === "image/png") return ".png";
    if (mime === "image/jpeg" || mime === "image/jpg" || mime === "image/pjpeg") {
        return ".jpg";
    }
    return null;
}

function isValidImageMagicBytes(filePath) {
    try {
        const fd = fs.openSync(filePath, "r");
        const buf = Buffer.alloc(8);
        const bytesRead = fs.readSync(fd, buf, 0, 8, 0);
        fs.closeSync(fd);
        if (bytesRead < 4) return false;

        // JPEG: FF D8 FF
        const isJpeg = buf[0] === 0xff && buf[1] === 0xd8 && buf[2] === 0xff;
        // PNG: 89 50 4E 47 0D 0A 1A 0A
        const isPng =
            bytesRead >= 8 &&
            buf[0] === 0x89 &&
            buf[1] === 0x50 &&
            buf[2] === 0x4e &&
            buf[3] === 0x47 &&
            buf[4] === 0x0d &&
            buf[5] === 0x0a &&
            buf[6] === 0x1a &&
            buf[7] === 0x0a;

        return isJpeg || isPng;
    } catch (_) {
        return false;
    }
}

function toPublicProfileImagePath(filename) {
    return `/uploads/profiles/${filename}`;
}

function safeUnlinkAbsolute(filePath) {
    try {
        if (filePath && fs.existsSync(filePath)) {
            fs.unlinkSync(filePath);
        }
    } catch (err) {
        console.warn("Failed to remove temp/old image file:", err.message);
    }
}

function safeDeleteProfileImage(publicOrRelativePath) {
    if (!publicOrRelativePath || typeof publicOrRelativePath !== "string") return;
    const normalized = publicOrRelativePath.replace(/\\/g, "/");
    if (!normalized.startsWith("/uploads/profiles/")) return;

    const filename = path.basename(normalized);
    if (!filename || filename === "." || filename === "..") return;

    const fullPath = path.join(PROFILES_DIR, filename);
    const resolvedDir = path.resolve(PROFILES_DIR);
    const resolvedTarget = path.resolve(fullPath);
    if (!resolvedTarget.startsWith(resolvedDir + path.sep)) return;

    safeUnlinkAbsolute(resolvedTarget);
}

const storage = multer.diskStorage({
    destination: (_req, _file, cb) => {
        ensureProfilesDir();
        cb(null, PROFILES_DIR);
    },
    filename: (req, file, cb) => {
        const ext = normalizeExtension(file.originalname, file.mimetype) || ".jpg";
        const rawUserId = req.params?.userId || req.body?.user_id || "new";
        const safeTag = String(rawUserId).replace(/[^a-zA-Z0-9_-]/g, "") || "new";
        const rand = crypto.randomBytes(4).toString("hex");
        cb(null, `user_${safeTag}_${Date.now()}_${rand}${ext}`);
    },
});

const upload = multer({
    storage,
    limits: { fileSize: MAX_PROFILE_IMAGE_BYTES },
    fileFilter: (_req, file, cb) => {
        const mime = (file.mimetype || "").toLowerCase();
        const ext = path.extname(file.originalname || "").toLowerCase();
        if (!ALLOWED_MIMES.has(mime)) {
            return cb(new Error("Only JPG, JPEG, and PNG images are allowed."));
        }
        // If browser/http client sent octet-stream, require explicit .jpg/.jpeg/.png filename extension
        if (mime === "application/octet-stream" && !ALLOWED_EXTENSIONS.has(ext)) {
            return cb(new Error("Only JPG, JPEG, and PNG image files are allowed."));
        }
        if (ext && !ALLOWED_EXTENSIONS.has(ext)) {
            return cb(new Error("Invalid image file format. Please select a JPG or PNG image."));
        }
        cb(null, true);
    },
});

function formatUploadError(err) {
    if (err && err.code === "LIMIT_FILE_SIZE") {
        return "Profile picture exceeds the maximum size limit of 5 MB.";
    }
    return err?.message || "Failed to process uploaded image.";
}

function handleOptionalProfileImageUpload(req, res, next) {
    const contentType = (req.headers["content-type"] || "").toLowerCase();
    if (!contentType.includes("multipart/form-data")) {
        return next();
    }
    upload.single("user_image")(req, res, (err) => {
        if (err) {
            return res.status(400).json({
                success: false,
                message: formatUploadError(err),
            });
        }
        if (req.file && !isValidImageMagicBytes(req.file.path)) {
            safeUnlinkAbsolute(req.file.path);
            req.file = null;
            return res.status(400).json({
                success: false,
                message: "Invalid image file. Only valid JPG, JPEG, and PNG images are allowed.",
            });
        }
        next();
    });
}

function handleRequiredProfileImageUpload(req, res, next) {
    upload.single("user_image")(req, res, (err) => {
        if (err) {
            return res.status(400).json({
                success: false,
                message: formatUploadError(err),
            });
        }
        if (!req.file) {
            return res.status(400).json({
                success: false,
                message: "Please select a JPG or PNG image to upload.",
            });
        }
        if (!isValidImageMagicBytes(req.file.path)) {
            safeUnlinkAbsolute(req.file.path);
            req.file = null;
            return res.status(400).json({
                success: false,
                message: "Invalid image file. Only valid JPG, JPEG, and PNG images are allowed.",
            });
        }
        next();
    });
}

function extractAuthenticatedUserId(req) {
    const raw =
        req.headers["x-user-id"] ??
        req.body?.auth_user_id ??
        req.body?.user_id ??
        req.query?.auth_user_id;
    if (raw === undefined || raw === null || String(raw).trim() === "") {
        return null;
    }
    const parsed = parseInt(String(raw).trim(), 10);
    return Number.isInteger(parsed) && parsed > 0 ? parsed : null;
}

module.exports = {
    UPLOADS_ROOT,
    PROFILES_DIR,
    MAX_PROFILE_IMAGE_BYTES,
    toPublicProfileImagePath,
    safeDeleteProfileImage,
    safeUnlinkAbsolute,
    handleOptionalProfileImageUpload,
    handleRequiredProfileImageUpload,
    extractAuthenticatedUserId,
};
