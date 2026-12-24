"""Problems the user can understand. Each code has a likely cause, a way out and whether trying again can help."""

CODES = {
    "PROCESSING_FAILED": ("Something went wrong while processing.", "Try again. If it fails again, look at the log file.", True),
    "INSUFFICIENT_RAM": ("The job needs more memory than is allowed or free.", "Close other programs, choose a smaller size, or raise the memory limit in Settings.", True),
    "INSUFFICIENT_STORAGE": ("The disk or the limit for temporary files is too small.", "Free some disk space, clean temporary files, or choose another folder in Settings.", True),
    "MODEL_MISSING": ("The AI model is not installed.", "Open AI Models and download it.", True),
    "MODEL_FAILED": ("The AI model could not run on this device.", "Set 'AI runs on' to CPU in Settings and try again.", True),
    "UNSUPPORTED_FILE": ("The app cannot read this kind of file.", "Convert the file to JPG, PNG or MP4 first.", False),
    "FILE_DAMAGED": ("Part of the file is missing or damaged.", "Copy the file again from its source. For a video, leave out the damaged scene.", False),
    "FILE_MISSING": ("The file was moved, renamed or deleted.", "Put it back in its old place, or add it to the project again.", True),
    "FILE_CHANGED": ("The original file changed after the job was created.", "Start a new job.", False),
    "NO_COLORS": ("The photo is very unclear, or the model does not work well on this processor.", "Repair or clean the photo first, or choose the colors by hand.", False),
    "NOTHING_TO_DO": ("Nothing is selected.", "Select or mark something first.", False),
    "FFMPEG_FAILED": ("FFmpeg could not read or write the media.", "Try another output format. The log file has the details.", True),
    "OUTPUT_INVALID": ("The result did not pass the check, so it was not kept.", "Try again. If it fails again, look at the log file.", True),
    "GPU_FAILED": ("The graphics driver could not run the model.", "The app continues on the CPU. A newer driver can help.", True),
    "DOWNLOAD_FAILED": ("The download was interrupted or the file is not the expected one.", "Check the internet connection and continue the download.", True),
    "PROJECT_CONFLICT": ("This project already exists on this device.", "Import it as a copy, or keep the existing one.", False),
    "PROJECT_INVALID": ("This is not a RestoreAI project file, or it is damaged.", "Export the project again.", False),
    "BUSY": ("Other work must end first.", "Wait for running jobs or cancel them.", True),
    "NOT_FOUND": ("The item no longer exists.", "Refresh the page.", False),
    "NOT_SUPPORTED": ("This device cannot do this work.", "Do it in the app on the PC.", False),
    "FILE_TOO_LARGE": ("The file is larger than allowed.", "Use a shorter or smaller file.", False),
    "PAIRING_CLOSED": ("The PC is not waiting for a phone, or the code is too old.", "Make a new code on the PC.", True),
    "PAIRING_FAILED": ("The code does not match.", "Check the code on the PC and try again.", True),
    "NOT_PAIRED": ("The PC does not accept this phone any more.", "Pair the phone with the PC again.", False),
    "PC_UNREACHABLE": ("The PC is off, asleep or in another network.", "Open RestoreAI Studio on the PC and use the same Wi-Fi.", True),
    "CLOUD_UNREACHABLE": ("There is no internet connection, or the cloud server is off.", "Check the internet connection.", True),
    "QUOTA_EXCEEDED": ("The monthly limit of the cloud server is used up.", "Do it on your own device, or raise the limit on the server.", False),
    "CONSENT_MISSING": ("Files go to the cloud only when you agree each time.", "Start the work again and agree to send the file.", False),
    "INVALID_INPUT": ("A value is not allowed.", "Check the values.", False),
}


class JobError(Exception):
    """An error with a message for the user and a code from CODES."""

    def __init__(self, message, code="PROCESSING_FAILED"):
        super().__init__(message)
        assert code in CODES
        self.code = code


def explain(code):
    cause, fix, retry = CODES.get(code) or CODES["PROCESSING_FAILED"]
    return {"code": code, "cause": cause, "fix": fix, "retry": retry}
