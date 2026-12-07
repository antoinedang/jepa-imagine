git submodule update --init --recursive

# 1. Install uv (if not already installed)
curl -LsSf https://astral.sh/uv/install.sh | sh

# 2. Create conda environment with FFmpeg
conda create -n jepa-wms python=3.10 ffmpeg=7 -c conda-forge -y
conda activate jepa-wms

cd jepa-wms
# Optional: Install dev dependencies
uv pip install -e ".[dev]"
# Install video generation deps
pip install -e '.[video-generation]' && cd ..

sudo apt install python3-dev build-essential libopengl0

# Install RoboSuite
cd robosuite
uv pip install -e . && cd ..
# Install RoboCasa
cd robocasa
uv pip install -e .
python robocasa/scripts/download_kitchen_assets.py   # Caution: Assets to be downloaded are around 20GB.
python robocasa/scripts/setup_macros.py && cd ..

mkdir -p datasets \
         logs \
         checkpoints \
         pretrained_encoders

PWD=$(pwd)

echo "export JEPAWM_HOME=$PWD" >> ~/.bashrc
echo "export JEPAWM_DSET=$PWD/datasets" >> ~/.bashrc
echo "export JEPAWM_LOGS=$PWD/logs" >> ~/.bashrc
echo "export JEPAWM_CKPT=$PWD/checkpoints" >> ~/.bashrc   # optional
echo "export JEPAWM_OSSCKPT=$PWD/pretrained_encoders" >> ~/.bashrc   # optional

source ~/.bashrc && cd $JEPAWM_HOME/jepa-wms && python setup_macros.py && conda activate jepa-wms

python src/scripts/download_data.py --dataset robocasa

# download dinov3 pretrained encoders from https://ai.meta.com/resources/models-and-libraries/dinov3-downloads/ and put into pretrained_encoders/dinov3/
# download jepa-wm trained model from https://huggingface.co/facebook/jepa-wms/blob/main/jepa_wm_droid.pth.tar
