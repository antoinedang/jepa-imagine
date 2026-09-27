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

sudo apt install python3-dev build-essential

# Install RoboSuite
git clone https://github.com/Basile-Terv/robosuite.git && cd robosuite
uv pip install -e . && cd ..

# Install RoboCasa
git clone https://github.com/Basile-Terv/robocasa.git && cd robocasa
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

# Single GPU
python -m evals.main --fname <config.yaml> --debug

# Grid evaluation (sweep over hyperparameters or epoch checkpoints)
python -m evals.simu_env_planning.run_eval_grid --env <env> --config <config.yaml>
