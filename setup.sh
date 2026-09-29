# 1. Install uv (if not already installed)
curl -LsSf https://astral.sh/uv/install.sh | sh

# 2. Create conda environment with FFmpeg
conda create -n jepa-wms python=3.10 ffmpeg=7 -c conda-forge -y
conda activate jepa-wms

# 3. Clone and install
git clone git@github.com:facebookresearch/jepa-wms.git
cd jepa-wms
# Optional: Install dev dependencies
uv pip install -e ".[dev]" && cd ..

sudo apt install python3-dev build-essential libopengl0

git submodule update --init --recursive

# Install RoboSuite
cd robosuite
uv pip install -e . && cd ..
# Install RoboCasa
cd robocasa
uv pip install -e .
python robocasa/scripts/download_kitchen_assets.py   # Caution: Assets to be downloaded are around 20GB.
python robocasa/scripts/setup_macros.py && cd ..

mkdir -p /mnt/c/Users/antoi/Documents/Projects/Git/jepa-imagine/datasets \
         /mnt/c/Users/antoi/Documents/Projects/Git/jepa-imagine/logs \
         /mnt/c/Users/antoi/Documents/Projects/Git/jepa-imagine/checkpoints \
         /mnt/c/Users/antoi/Documents/Projects/Git/jepa-imagine/pretrained_encoders

echo "export JEPAWM_HOME=/mnt/c/Users/antoi/Documents/Projects/Git/jepa-imagine" >> ~/.bashrc
echo "export JEPAWM_DSET=/mnt/c/Users/antoi/Documents/Projects/Git/jepa-imagine/datasets" >> ~/.bashrc
echo "export JEPAWM_LOGS=/mnt/c/Users/antoi/Documents/Projects/Git/jepa-imagine/logs" >> ~/.bashrc
echo "export JEPAWM_CKPT=/mnt/c/Users/antoi/Documents/Projects/Git/jepa-imagine/checkpoints" >> ~/.bashrc   # optional
echo "export JEPAWM_OSSCKPT=/mnt/c/Users/antoi/Documents/Projects/Git/jepa-imagine/pretrained_encoders" >> ~/.bashrc   # optional

source ~/.bashrc && cd $JEPAWM_HOME/jepa-wms && python setup_macros.py && conda activate jepa-wms

python src/scripts/download_data.py --dataset robocasa

# Single GPU eval final model from paper
python -m evals.main \
  --fname configs/evals/simu_env_planning/droid/jepa-wm/droid_L2_cem_sourcedset_H3_nas3_maxnorm01_ctxt2_gH3_r256_alpha0_ep64_decode.yaml \
  --debug

# download dinov3 pretrained encoders from https://ai.meta.com/resources/models-and-libraries/dinov3-downloads/ and put into pretrained_encoders/dinov3/
# download jepa-wm trained model from https://huggingface.co/facebook/jepa-wms/blob/main/jepa_wm_droid.pth.tar

# Save a simulator-rendered video
python visualize_robocasa_one_trajectory.py --agent expert --n 1

# Optional: choose another available camera
python visualize_robocasa_one_trajectory.py --agent expert --n 1 --render-camera robot0_frontview


# render out an eval with a real vjepa agent
python visualize_robocasa_one_trajectory.py \
  --agent vjepa \
  --eval-config configs/evals/simu_env_planning/rcasa_custom/jepa-wm/place_L2_cem_sourcedset_H3_nas1_maxnorm005_scaleact_repeat5_fskip5_max60_ctxt2.yaml \
  --n 1 \
  --device cuda:0
